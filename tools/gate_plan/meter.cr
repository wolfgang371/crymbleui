# THE METER of the gate tool (tools/gate_plan.cr builds it into temp/gate-plan/ and runs each step through it):
#   meter PEAK_FILE LIMIT_SECONDS COMMAND...
# runs COMMAND as its one child, waits for it, writes three lines to PEAK_FILE - "LARGEST_KB", "ended" (or "timeout",
# below) and the step's end time (RFC 3339, UTC: the gate tool's cost record takes it from here, as the tool reads no
# clock of its own) - and exits with the child's status (128 + N for a signal N, 127 when it cannot start). It is a process of its own so that its measure is the step's
# alone: getrusage(RUSAGE_CHILDREN)'s ru_maxrss - the largest resident set any SINGLE process of the step's tree
# reached (the kernel carries each reaped child's peak up to its parent). It is the tree's child subreaper (Linux
# prctl): a process whose parent ends is reparented to the meter, not away, so the tree stays whole, and the meter
# reaps it. It is not the step's total: where two large processes live at once, their sum exceeds it.
#
# THE TIME LIMIT: a step still running LIMIT_SECONDS after it started is killed with its whole tree - every process
# that descends from the meter, however deep (a compiler in another systemd scope, a job in a process group of its
# own, an orphan reparented to the meter) - with SIGKILL, swept again until none of it lives (a zombie runs nothing);
# PEAK_FILE's second line is then "timeout". A hung step's processes are not asked to stop: they are hung. A process
# that left the tree before the limit by a subreaper of its own is beyond it.

lib LibC
  fun prctl(option : Int, ...) : Int
end

PR_SET_CHILD_SUBREAPER = 36

USAGE = "usage: meter PEAK_FILE LIMIT_SECONDS COMMAND..."

# The living descendants of process `me` (by parent, however deep)
def step_tree(me : Int32) : Array(Int32)
  procs = Dir.children("/proc").compact_map do |name|
    pid = name.to_i? || next
    stat = File.read("/proc/#{pid}/stat") rescue next
    # "pid (comm) state ppid ...": comm may hold spaces and parentheses, so the fields after its last ')'
    fields = stat[((stat.rindex(')') || next) + 2)..].split(' ')
    {pid, fields[0], fields[1].to_i}
  end
  children = procs.group_by { |(_, _, ppid)| ppid }
  tree = [] of Int32
  todo = [me]
  while parent = todo.pop?
    children[parent]?.try &.each do |(pid, state, _)|
      todo << pid
      tree << pid unless state == "Z"
    end
  end
  tree
end

peak_file = ARGV[0]? || abort USAGE
limit = ARGV[1]?.try(&.to_f?).try { |s| s if s > 0 } || abort USAGE
command = ARGV[2..]
abort USAGE if command.empty?

me = Process.pid.to_i32
LibC.prctl(PR_SET_CHILD_SUBREAPER, 1)
timed_out = false
code = begin
  process = Process.new(command[0], command[1..], input: :inherit, output: :inherit, error: :inherit)
  spawn do
    sleep limit.seconds
    next if process.terminated?
    timed_out = true
    STDERR.puts "meter: #{command[0]}: still running at its limit of #{limit} s: its process tree is killed"
    step_tree(me).each { |pid| Process.signal(Signal::KILL, pid) rescue nil }
  end
  status = process.wait
  status.exit_code? || 128 + (status.exit_signal?.try(&.value) || 0)
rescue e : IO::Error | File::Error
  STDERR.puts "meter: #{command[0]}: #{e.message}"
  127
end
# what the first kill missed (forked since, or reparented to the meter) is killed too, until none of the tree lives
if timed_out
  500.times do
    victims = step_tree(me)
    break if victims.empty?
    victims.each { |pid| Process.signal(Signal::KILL, pid) rescue nil }
    sleep 20.milliseconds
  end
end
LibC.getrusage(LibC::RUSAGE_CHILDREN, out usage)
File.write(peak_file, "#{usage.ru_maxrss}\n#{timed_out ? "timeout" : "ended"}\n#{Time.utc.to_rfc3339}\n")
exit timed_out ? 124 : code
