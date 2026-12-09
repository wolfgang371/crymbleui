module CrymbleUI
  # THE LIBRARY'S DIAGNOSTIC FLAGS, each an environment variable read ONCE, at program start (the class
  # variables' initializers run from the main, in require order), never on a frame's path: getenv scans the whole environment, so a read per frame, per layer pass or
  # per matrix layout costs every frame in proportion to the environment's size (measured 2026-11-02: one variable
  # more, panel_drag +121 instructions a cycle) - a cost every user pays so that someone can read a trace.
  # The variable a flag reads is fixed here; a process (a spec, a debugger) switches one through its setter.
  #   CRYMBLE_AUTOSIZE_LOG     [autosize] per full auto-size sweep (VirtualMatrix)
  #   CRYMBLE_PLACEMENT_LOG    [place] per cell placement (VirtualMatrix)
  #   CRYMBLE_STICKY_LOG       [sticky] / [compound] per sticky layout and compound disposition (VirtualMatrix)
  #   CRYMBLE_CARET_LOG        [caret] per frame, the cursor cell's caret (VirtualMatrix)
  # Not here: CRYMBLE_WORKLOG (a path, read where a renderer's FrameWorkLog is made) and CRYMBLE_INPUTLOG (InputLog's
  # path, read once) - each read once already, by what it configures.
  module Diagnostics
    class_property? autosize_log : Bool = ENV.has_key?("CRYMBLE_AUTOSIZE_LOG")
    class_property? placement_log : Bool = ENV.has_key?("CRYMBLE_PLACEMENT_LOG")
    class_property? sticky_log : Bool = ENV.has_key?("CRYMBLE_STICKY_LOG")
    class_property? caret_log : Bool = ENV.has_key?("CRYMBLE_CARET_LOG")
  end
end
