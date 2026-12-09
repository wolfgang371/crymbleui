require "../../src/testing/perf_counters"

# OTHER EVENTS THAT WANT THE COUNTERS, on purpose. A PMU has a few counters a thread (this AMD Zen+: 6, one held by
# the NMI watchdog); every perf event open on the thread competes for them - an enclosing `perf stat`'s (inherited
# into the process's threads), another counter's. Flexible events that do not all fit are rotated (multiplexed:
# each counts part of the time); pinned ones are scheduled first, and one that finds too few counters left goes into
# error and counts nothing. Whether a process has such neighbours is its environment's matter, so a spec of
# PerfCounters makes them: `with_competitors` opens `count` single instructions:u events on the calling thread (pid 0
# / cpu -1), pinned or flexible, for the block. And it asks the environment without the library under test:
# `pinned_group_fits?` - whether a pinned group of three gets counters on this thread here. (perf_event_attr by
# hand: the adversary and the probe are not the code they judge.)
def with_competitors(count : Int32, pinned : Bool, & : -> _) : Nil
  fds = Array.new(count) { open_instructions_event(pinned, -1) }
  begin
    fds.all?(&.>=(0)) || raise "a competing event did not open: #{fds}"
    yield
  ensure
    fds.each { |fd| close_event(fd) }
  end
end

# Whether a pinned group of three instructions:u events counts on the calling thread here the whole time: its
# read() whole, enabled == running - false where pinned events before it (the CPU's, root's) leave it too few counters
def pinned_group_fits? : Bool
  leader = open_instructions_event(true, -1)
  return false if leader < 0
  members = {open_instructions_event(false, leader), open_instructions_event(false, leader)}
  words = Slice(UInt64).new(6, 0_u64)
  sum = 0_u64
  1_000.times { |i| sum &+= i } # something to count
  bytes = -1_i64
  {% if flag?(:unix) %}
    bytes = LibC.read(leader, words.to_unsafe.as(Void*), words.bytesize).to_i64
  {% end %}
  {*members, leader}.each { |fd| close_event(fd) }
  members.all?(&.>=(0)) && bytes == words.bytesize && words[0] == 3 && words[1] == words[2] && words[2] > 0
end

# Off Linux x86_64 no event opens (-1), as PerfCounters' own open_fd; off Unix LibC has no read / close
private def open_instructions_event(pinned : Bool, group : Int32) : Int32
  {% if flag?(:linux) && flag?(:x86_64) %}
    # struct perf_event_attr, PERF_ATTR_SIZE_VER0
    attr = Bytes.new(64)
    attr.to_unsafe.as(UInt32*)[1] = 64_u32                                               # size; type 0 (hardware)
    (attr.to_unsafe + 8).as(UInt64*).value = 1_u64                                       # PERF_COUNT_HW_INSTRUCTIONS
    (attr.to_unsafe + 32).as(UInt64*).value = (1_u64 << 0) | (1_u64 << 1) | (1_u64 << 3) # time enabled, running; group
    # exclude_kernel, exclude_hv; pinned (a leader only)
    (attr.to_unsafe + 40).as(UInt64*).value = (1_u64 << 5) | (1_u64 << 6) | (pinned ? 1_u64 << 2 : 0_u64)
    CrymbleUI::Testing::PerfCounters::LibPerf.syscall(CrymbleUI::Testing::PerfCounters::PERF_EVENT_OPEN, attr.to_unsafe,
      0, -1, group, 0_u64).to_i32
  {% else %}
    -1
  {% end %}
end

private def close_event(fd : Int32) : Nil
  {% if flag?(:unix) %}
    LibC.close(fd) if fd >= 0
  {% end %}
end
