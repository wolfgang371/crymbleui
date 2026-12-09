module CrymbleUI::Testing
  {% if flag?(:linux) %}
    # This process's own handle on its running image: the kernel's file behind /proc/self/exe, which stays this image
    # however its path changes. Under valgrind the open is the program's (valgrind hands it its client), where
    # /proc/<pid>/exe would be valgrind's own tool - but valgrind opens its client by NAME, so it is opened as the
    # program starts, before its file can go. A process that cannot open it (no /proc; under valgrind, started from
    # a file already gone) runs on: only asking for it fails
    @@own_image : Int32 = LibC.open("/proc/self/exe", LibC::O_RDONLY | LibC::O_CLOEXEC)
  {% end %}

  # The program a spec child runs to be this very process again (a child of the spec binary, its scorecard or its
  # callgrind child, directly or under a wrapper such as setarch or valgrind) - the one way spec code names its own
  # executable (the tripwire: spec/testing/own_executable_spec.cr). `crystal spec` writes every spec binary to one
  # shared path and deletes it at its end, so another run may have deleted or replaced the file this process started
  # from. On Linux: this process's open image by its descriptor, which a child (or a wrapper the child is) opens while
  # this process lives - whatever became of the file. Elsewhere the path it was started from: a running Windows exe
  # cannot be deleted or renamed over, and macOS is no supported platform.
  def self.own_executable : String
    {% if flag?(:linux) %}
      raise "/proc/self/exe did not open as this process started: it cannot name its own image" if @@own_image < 0
      "/proc/#{Process.pid}/fd/#{@@own_image}"
    {% else %}
      Process.executable_path || raise "no path for this process's own executable"
    {% end %}
  end
end
