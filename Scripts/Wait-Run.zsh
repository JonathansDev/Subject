#!/bin/zsh
# Wait for one CI run in the current Phase repository, keeping this Mac awake only while waiting, and
# rerun it when its only trouble is that GitHub never gave a job a Mac: such a job ends cancelled with
# no step run. A job that ran and failed, timed out or was cancelled after it started is never rerun.
#
#   Scripts/Wait-Run.zsh <run id>             wait until the run ends; exit 0 green, 1 not green
#   Scripts/Wait-Run.zsh <run id> --started   return once every job has a Mac, printing when each
#                                             started, so a long run can be left to finish alone
#
# At most 3 reruns; then it stops and says GitHub had no Mac. Exit 2 means the script itself could
# not go on (bad arguments, GitHub unreachable for 30 minutes).

emulate -L zsh
setopt pipe_fail

root=${0:A:h:h}
fail() { print -u2 -r -- "Wait-Run stopped: $1"; exit 2 }

run=$1 mode=${2:-end}
[[ $run == <-> ]] || fail "give the run's id, a number"
[[ $mode == (end|--started) ]] || fail "unknown option $mode"
repository=JonathansDev/$(<$root/Scripts/Phase)
most_reruns=3

# Keeps the Mac from idle sleep while this script waits; ends with the script.
caffeinate -i -w $$ &!

# The run's state as JSON; retried for up to 30 minutes when GitHub cannot be reached.
state() {
  local tries=0 json
  until json=$(gh run view $run --repo $repository --json status,conclusion,attempt,jobs 2>/dev/null); do
    (( ++tries < 30 )) || fail "GitHub did not answer about run $run for 30 minutes"
    sleep 60
  done
  print -r -- $json
}

# Jobs GitHub cancelled before giving them a Mac, and jobs that ended badly after they started.
unstarted='[.jobs[] | select(.conclusion == "cancelled" and (.steps | length) == 0) | .name]'
broken='[.jobs[] | select(.status == "completed"
  and (.conclusion | IN("success", "skipped") | not)
  and ((.conclusion == "cancelled" and (.steps | length) == 0) | not)) | "\(.name): \(.conclusion)"]'
# The last job, Public log, needs no Mac and starts only when all others have ended.
waiting='[.jobs[] | select(.status != "completed" and (.steps | length) == 0 and .name != "Public log") | .name]'

reruns=0
while true; do
  json=$(state)
  run_status=$(jq -r .status <<<$json)

  if [[ $mode == --started && $run_status != completed ]] && [[ $(jq -r "$waiting | length" <<<$json) == 0 ]]; then
    print "Run $run, attempt $(jq -r .attempt <<<$json): every job has a Mac."
    jq -r '.jobs[] | "  \(.name): \(.status), started \(.startedAt)"' <<<$json
    exit 0
  fi
  if [[ $run_status != completed ]]; then
    sleep 60
    continue
  fi

  failures=$(jq -r "$broken | .[]" <<<$json)
  if [[ -n $failures ]]; then
    print -r -- "Run $run ended with a real failure; it is not rerun:"
    print -rl -- ${(f)failures/#/  }
    exit 1
  fi
  never_started=$(jq -r "$unstarted | .[]" <<<$json)
  if [[ -z $never_started ]]; then
    print "Run $run, attempt $(jq -r .attempt <<<$json): green."
    exit 0
  fi
  if (( reruns >= most_reruns )); then
    print -r -- "GitHub gave no Mac to these jobs after $reruns reruns of run $run:"
    print -rl -- ${(f)never_started/#/  }
    exit 1
  fi
  print -r -- "GitHub gave no Mac to these jobs; rerunning them:"
  print -rl -- ${(f)never_started/#/  }
  gh run rerun $run --repo $repository --failed >/dev/null || fail "GitHub refused to rerun run $run"
  (( reruns++ ))
  sleep 60
done
