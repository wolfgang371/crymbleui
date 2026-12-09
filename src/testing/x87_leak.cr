# Test support for the x87 guard (src/platform/x87_guard.cr): make the faults a miscompile makes, and look at
# the FPU with a probe of its own. The guard must not judge itself, so the probe reads the state with a
# different instruction (fxsave, where the guard uses fnstenv) and shares no code with it.
#
# Required by spec helpers only, never by crymble-ui.cr: shipping a way to corrupt the FPU in an app buys
# nothing. Off x86_64 the helpers are stubs (nothing leaks, the probe always reads clean).
module CrymbleUI
  module Testing
    module X87Leak
      extend self

      {% if flag?(:x86_64) %}
        # Pushes `n` values onto the x87 stack and leaves them there, as the miscompiled tail jump does. Past 8
        # the stack overflows (SF and C1 set). NoInline and volatile, so the pushes happen where the caller
        # asked for them and are never folded away.
        @[NoInline]
        def leak_x87(n : Int32) : Nil
          n.times { asm("fld1" ::: "memory" : "volatile") }
        end

        # Pops an empty stack: status 0x0841 (IE, SF, TOP 1) with every tag still empty - the fault a tag
        # check alone would miss.
        @[NoInline]
        def underflow_x87 : Nil
          asm("fstp %st(0)" ::: "memory" : "volatile")
        end

        # An x87-computed 1.0, the way a victim of the leak reads its value: on a full stack the load
        # overflows and the result is NaN.
        @[NoInline]
        def x87_one : Float64
          value = 0.0
          p = pointerof(value)
          asm("fld1\n\tfstpl ($0)" :: "r"(p) : "memory" : "volatile")
          value
        end

        # Every register empty, TOP 0 and SF clear: the state the ABI promises between calls.
        def x87_stack_empty? : Bool
          _, fsw, ftw = fxsave_words
          fsw & 0x3840 == 0 && ftw == 0 # TOP (bits 11-13) and SF (bit 6); the abridged tag byte, 1 = in use
        end

        def x87_control_word : UInt16
          fxsave_words[0]
        end

        # Runs the block under control word `cw` (0x27F is the Windows x64 default, 0x37F Linux's) and puts the
        # previous one back, whatever the block does.
        def with_x87_control_word(cw : UInt16, & : -> T) : T forall T
          saved = x87_control_word
          load_x87_control_word(cw)
          begin
            yield
          ensure
            load_x87_control_word(saved)
          end
        end

        private def load_x87_control_word(cw : UInt16) : Nil
          word = cw
          p = pointerof(word)
          asm("fldcw ($0)" :: "r"(p) : "memory" : "volatile")
        end

        # {control word, status word, abridged tag byte} from fxsave, which stores the state without changing
        # it (fnsave would reinitialize, fnstenv masks exceptions). Its area must be 16-byte aligned.
        private def fxsave_words : {UInt16, UInt16, UInt8}
          area = uninitialized StaticArray(UInt8, 528)
          p = Pointer(UInt8).new((area.to_unsafe.address + 15) & ~15_u64)
          asm("fxsave ($0)" :: "r"(p) : "memory" : "volatile")
          {p.as(UInt16*)[0], p.as(UInt16*)[1], p[4]}
        end
      {% else %}
        def leak_x87(n : Int32) : Nil
        end

        def underflow_x87 : Nil
        end

        def x87_one : Float64
          1.0
        end

        def x87_stack_empty? : Bool
          true
        end

        def x87_control_word : UInt16
          0_u16
        end

        def with_x87_control_word(cw : UInt16, & : -> T) : T forall T
          yield
        end
      {% end %}
    end
  end
end
