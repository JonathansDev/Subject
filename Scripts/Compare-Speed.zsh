#!/bin/zsh
# Compares the measurements of two checkouts on one Mac, because the times of two CI runs come from
# two machines and differ more than most changes to the code do.
#
#   Scripts/Compare-Speed.zsh <old checkout> <new checkout> [<rounds>]
#
# It builds both in release and runs their benchmark programs in turn, at least 10 rounds, the side
# that goes first changing each round. For every measurement it prints the median of each side and
# their ratio, new to old: 0.80 means the new side takes 80% of the old one's time. A sealed module's
# lines give only spec, rule and ratio, in the order its benchmark measures; everything else goes to
# the log, which CI seals. The sealed core must be open in both checkouts.
#
# It works on copies, in which the benchmarks print their times in full: two decimals of a millisecond
# are too coarse for times of a few hundredths.

emulate -L zsh
setopt extended_glob pipe_fail

fail() { print -u2 -r -- "Comparison stopped: $1"; exit 2 }
(( $# == 2 || $# == 3 )) || fail "usage: Scripts/Compare-Speed.zsh <old checkout> <new checkout> [<rounds>]"
rounds=${3:-10}
[[ $rounds == <10-> ]] || fail "at least 10 rounds"
typeset -A checkout=(old ${1:A} new ${2:A})

root=${0:A:h:h}
work=$(mktemp -d) || exit 2
trap 'rm -rf $work' EXIT
# In CI the helpers' log is the one that gets sealed; elsewhere it stays in a folder of its own.
if [[ -z $RUNNER_TEMP ]]; then
  RUNNER_TEMP=$(mktemp -d) || exit 2
  print "Log: $RUNNER_TEMP/Checks.log"
fi
cd $root || exit 2
source Scripts/CI-Helpers.zsh
sealed=($(sealed_specs))

for side in old new; do
  [[ -f $checkout[$side]/Package.swift ]] || fail "the $side checkout has no Package.swift"
  while read -r entry; do
    [[ -z $entry || -e $checkout[$side]/$entry ]] || fail "open the sealed core in the $side checkout first"
  done < $checkout[$side]/Scripts/Core-Paths
  mkdir $work/$side || exit 2
  tar -cf - --exclude ./.build --exclude ./.git -C $checkout[$side] . | tar -xf - -C $work/$side \
    || fail "could not copy the $side checkout"

  measurement=$work/$side/Sources/FugueCheck/Measure/Measurement.swift
  header='private static func formatTwoDecimals(_ value: Double) -> String {'
  [[ $(grep -cF -- $header $measurement) == 1 ]] || fail "formatTwoDecimals is not where it was in the $side checkout"
  sed -i '' "s/$header/& if value >= 0.001 { return String(value) }/" $measurement || exit 2

  cd $work/$side || exit 2
  quiet_build "Release build of the $side checkout" swift build -c release $testing_build_flags || exit 1
  programs=(.build/release/*Benchmarks(N.x))
  (( ${#programs} )) || fail "the $side checkout built no benchmark"
done

# The same tier for both sides, so each measures as many runs as the other.
export FUGUE_TIER=merge
unset FUGUE_PREVIOUS_MEASUREMENTS
if [[ -d $dev_frameworks ]]; then
  export DYLD_FRAMEWORK_PATH="${dev_frameworks}${DYLD_FRAMEWORK_PATH:+:$DYLD_FRAMEWORK_PATH}"
fi

keys=()
typeset -A values units
measure() { # side round
  local side=$1 program line key value unit found code
  cd $work/$side || exit 2
  for program in .build/release/*Benchmarks(N.x); do
    print "== Round $2, $side, ${program:t}" >> $log
    # 1 also stands for a missed target, which is not what this compares.
    code=0
    $program > $work/one.txt 2>> $log || code=$?
    cat $work/one.txt >> $log
    (( code <= 1 )) || fail "a benchmark of the $side checkout ended with $code; the log says which"
    found=0
    while IFS= read -r line; do
      if [[ $line == (#b)(*)", 99th percentile "([0-9.]##)" ms "* ]]; then
        unit=ms
      elif [[ $line == (#b)(*)", "([0-9]##)" bytes, target "* ]]; then
        unit=bytes
      else
        continue
      fi
      key=$match[1] value=$match[2]
      found=1
      (( ${keys[(Ie)$key]} )) || keys+=($key)
      units[$key]=$unit
      values[$side:$key]+="$value "
    done < $work/one.txt
    (( found )) || fail "a benchmark of the $side checkout printed no measurement; the log says which"
  done
}

for (( round = 1; round <= rounds; round++ )); do
  if (( round % 2 )); then order=(old new); else order=(new old); fi
  for side in $order; do measure $side $round; done
done

median() { # numbers...
  print -rl -- "$@" | sort -g | awk '{ v[NR] = $1 } END { m = int((NR + 1) / 2); print (NR % 2 ? v[m] : (v[m] + v[m + 1]) / 2) }'
}

{ print "== Comparison of $checkout[old] and $checkout[new], $rounds rounds" } >> $log
print "Medians of $rounds rounds, old and new in turn:"
for key in $keys; do
  old=(${=values[old:$key]}) new=(${=values[new:$key]})
  # The two sides may not measure the same things.
  if (( ${#old} != rounds || ${#new} != rounds )); then
    print -r -- "$key: measured ${#old} times on the old side and ${#new} on the new" >> $log
    print -r -- "${key%%:*}: not measured on both sides"
    continue
  fi
  old_median=$(median $old) new_median=$(median $new)
  ratio=$(awk -v old=$old_median -v new=$new_median 'BEGIN { if (old > 0) printf "%.2f", new / old; else print "unknown" }')
  if [[ $units[$key] == ms ]]; then format='%.4f'; else format='%.0f'; fi
  line="$key: old $(printf $format $old_median) $units[$key], new $(printf $format $new_median) $units[$key], ratio $ratio"
  { print -r -- $line; print -r -- "  old: $old"; print -r -- "  new: $new" } >> $log
  if (( ${sealed[(Ie)${key%% *}]} )); then
    print -r -- "${key%%:*}: ratio $ratio"
  else
    print -r -- $line
  fi
done
