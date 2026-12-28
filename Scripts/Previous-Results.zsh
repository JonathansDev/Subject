#!/bin/zsh
# CI's Previous results step: fetches the newest list of tests that passed in main's code on one macOS
# generation, with the measurements of the same run. A list counts when its run was on main, or was the
# merge check of a commit that main holds now. Without a list, a rule test that stops passing looks like
# one that never passed, so a question GitHub does not answer stops the step instead of passing for
# "no list".
#
#   Scripts/Previous-Results.zsh <runner> <folder>   fetch and open them; the key is in FUGUE_KEY
#   Scripts/Previous-Results.zsh --find <runner>     only print the id of the run it would take
#
# It needs GITHUB_REPOSITORY, and GITHUB_RUN_ID in CI. The folder gets passed-now.txt and, when the run
# kept any, measurements.txt.

emulate -L zsh
setopt pipe_fail

root=${0:A:h:h}
fail() { print -u2 -r -- "Previous results stopped: $1"; exit 1 }
find_only=0
if [[ $1 == --find ]]; then find_only=1; shift; fi
runner=$1 folder=$2
[[ -n $runner && -n $GITHUB_REPOSITORY ]] && (( find_only || $# == 2 )) \
  || fail "usage: Scripts/Previous-Results.zsh [--find] <runner> <folder>, with GITHUB_REPOSITORY set"

# Runs a command up to three times, for a moment in which GitHub does not answer.
retried() {
  local try
  for try in 1 2 3; do
    "$@" && return 0
    (( try < 3 )) && sleep $(( try * ${RETRY_SECONDS:-10} ))
  done
  return 1
}

artifacts() {
  gh api --method GET "repos/$GITHUB_REPOSITORY/actions/artifacts" -f name="Passed tests $runner" -F per_page=50 \
    --jq '.artifacts | map(select(.expired | not)) | sort_by(.created_at) | reverse
      | .[] | "\(.workflow_run.id) \(.workflow_run.head_branch) \(.workflow_run.head_sha)"'
}
# Main holds a commit when it is main's newest or behind it.
on_main() { gh api "repos/$GITHUB_REPOSITORY/compare/main...$1" --jq .status }

lists=$(retried artifacts) || fail "GitHub did not say which runs kept a list"
taken=
for line in ${(f)lists}; do
  parts=(${=line})
  [[ $parts[1] == $GITHUB_RUN_ID ]] && continue
  if [[ $parts[2] != main ]]; then
    state=$(retried on_main $parts[3]) || fail "GitHub did not say whether main holds a run's commit"
    [[ $state == (identical|behind) ]] || continue
  fi
  taken=$parts[1]
  break
done
if [[ -z $taken ]]; then
  print "No run of main's code on $runner has kept a list yet, so no rule test can be told to have stopped passing."
  exit 0
fi
if (( find_only )); then print -r -- $taken; exit 0; fi

mkdir -p $folder || exit 1
download() { gh run download $taken --repo $GITHUB_REPOSITORY --name "$1 $runner" --dir $folder > /dev/null }
retried download "Passed tests" || fail "the list of run $taken could not be downloaded"
# A run may have kept no measurements; that only takes the slowdown warnings away.
download Measurements 2> /dev/null || print "Run $taken kept no measurements."
# Both are sealed, because they name the sealed core's tests and measurements.
for list in passed-now measurements; do
  [[ -f $folder/$list.sealed ]] || continue
  print -r -- $FUGUE_KEY | swift $root/Scripts/Seal.swift open Results $folder/$list.sealed $folder/$list.txt \
    || fail "$list of run $taken does not open"
done
[[ -s $folder/passed-now.txt ]] || fail "the list of run $taken is empty"
print "Compared with run $taken, the newest one of main's code on $runner."
