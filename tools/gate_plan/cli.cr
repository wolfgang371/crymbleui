require "../gate_plan"

# `tools/gate-plan.sh` runs this, built into temp/gate-plan/: the gate tool on the repository this file is in (--root
# names another). Run mode refuses under a snap's AppArmor profile (a `crystal run` of the snap's compiler puts its
# program under it): every step would inherit it, and a snap command a step starts finds each file the step opened for
# it replaced by /dev/null (the header of tools/gate_plan.cr).
label = (File.read("/proc/self/attr/current") rescue "")
if ARGV.includes?("--run")
  built = ENV["GATE_PLAN_FROM_SCRIPT"]? == "1" # tools/gate-plan.sh sets it for the program it builds and starts
  if refusal = GatePlan.refusal(label, built)
    STDERR.puts refusal
    exit 3
  end
end
exit GatePlan.main(ARGV, File.expand_path("../..", __DIR__), STDOUT, STDERR)
