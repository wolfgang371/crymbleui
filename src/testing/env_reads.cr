# Instrumentation (specs only): how many times this process read an environment variable through Crystal's ENV
# (ENV[]?, ENV[], ENV.fetch, ENV.has_key? all end in Crystal::System::Env.get / has_key?, which call getenv). getenv
# scans the whole environment: a read on a per-frame path costs every frame a cost proportional to the environment's
# size (measured: one variable more, panel_drag +121 instructions a cycle). Required by the spec that asserts the
# library reads none while frames render - never by an app or the scorecard runner.
module CrymbleUI
  module Testing
    module EnvReads
      @@count = 0_u64

      def self.count : UInt64
        @@count
      end

      def self.note : Nil
        @@count &+= 1
      end

      # The reads `block` made
      def self.during(&) : UInt64
        before = @@count
        yield
        @@count &- before
      end
    end
  end
end

module Crystal::System::Env
  def self.get(key : String) : String?
    CrymbleUI::Testing::EnvReads.note
    previous_def
  end

  def self.has_key?(key : String) : Bool
    CrymbleUI::Testing::EnvReads.note
    previous_def
  end
end
