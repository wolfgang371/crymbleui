# shellcheck shell=bash
# Sourced by the scripts that run a wasm32-wasi program under Node's WASI (spec.sh here, an app's spec runner such as
# Embrace's web/spec-wasm.sh): one way to run one, so a node that dies is reported the same everywhere. The sourcing
# script defines `fail MESSAGE` (it exits); the messages name that script.
RUN_WASM_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# Runs run.mjs on a module (the steps that execute wasm) with core dumps on, in the foreground (a background node
# ignores Ctrl-C): the log goes to LOG, node's status is returned - call it in a condition. A status above 128 fails
# the calling script, naming the step and where node's core went: the soak crashed node once and left none (core limit 0).
run_wasm() { # STEP LOG MODE MODULE
  local step=$1 log=$2 rc=0
  (
    ulimit -c unlimited 2> /dev/null || ulimit -c "$(ulimit -Hc)"
    echo $BASHPID > "$log.pid" # exec keeps this pid: node's
    exec node --no-warnings "$RUN_WASM_DIR/spec/run.mjs" "$3" "$4"
  ) > "$log" 2>&1 || rc=$?
  [ $rc -le 128 ] && return $rc
  tail -5 "$log" >&2
  # (a wasm program's own exit status can exceed 128 too; a core found says it was a signal)
  echo "${0##*/}: $step: node ended with status $rc (signal $(kill -l $rc 2> /dev/null || echo none), if a signal); core: $(core_place "$(< "$log.pid")")" >&2
  fail "$step: node died"
}
# Where the kernel put the core of process PID, by /proc/sys/kernel/core_pattern (read, never changed).
core_place() { # PID
  local pid=$1 pattern glob
  [ "$(ulimit -Hc)" != 0 ] || { echo "none, the hard core limit is 0"; return; }
  pattern=$(cat /proc/sys/kernel/core_pattern 2> /dev/null) || { echo "place unknown (no core_pattern)"; return; }
  case $pattern in
    *apport*) # apport writes it after node's exit: core.<exe>.<uid>.<boot id>.<pid>.<time>
      glob=/var/lib/apport/coredump/core.*.$(cat /proc/sys/kernel/random/boot_id).$pid.*
      for _ in {1..10}; do
        compgen -G "$glob" && return
        sleep 1
      done
      echo "none appeared within 10 s as $glob (apport's reasons: /var/log/apport.log)" ;;
    '|'*) echo "piped to ${pattern#|}" ;;
    *)
      [[ $pattern == *%p* ]] || [ "$(cat /proc/sys/kernel/core_uses_pid)" != 1 ] || pattern=$pattern.$pid
      pattern=${pattern//%p/$pid}
      [[ $pattern == /* ]] || pattern=$PWD/$pattern # relative to node's cwd: this one
      [ -e "$pattern" ] || pattern="none at $pattern"
      echo "$pattern (other %-fields unexpanded)" ;;
  esac
}

