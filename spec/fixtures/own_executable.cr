# A program that runs itself again after the file it was started from changed (spec/testing/own_executable_spec.cr).
#   own_executable <its path> <delete|replace> <before|between> [wrapper argv...]
# It deletes that file, or renames a script printing REPLACED over it, BEFORE it asks own_executable or BETWEEN
# asking and running the answer (the answer resolved, then the file swapped, then opened), then runs its answer,
# under the wrapper if one is given, and prints what that printed and its exit code.
require "../../src/testing/own_executable"

if ENV["OWN_EXECUTABLE_CHILD"]?
  puts "OWN IMAGE"
  exit
end

path, change, order = ARGV[0], ARGV[1], ARGV[2]
wrapper = ARGV[3..]
swap = -> do
  if change == "delete"
    File.delete(path)
  else
    File.write("#{path}.new", "#!/bin/sh\necho REPLACED\n")
    File.chmod("#{path}.new", 0o755)
    File.rename("#{path}.new", path)
  end
end
swap.call if order == "before"
exe = CrymbleUI::Testing.own_executable
swap.call if order == "between"
argv = wrapper + [exe]
captured = IO::Memory.new
begin
  status = Process.run(argv.first, argv[1..], env: {"OWN_EXECUTABLE_CHILD" => "1"}, output: captured, error: captured)
  puts captured
  puts "EXIT #{status.exit_code}"
rescue ex
  puts captured
  puts "NOT RUN #{ex.message}"
end
