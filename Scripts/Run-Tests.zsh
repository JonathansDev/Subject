#!/bin/zsh
# CI's Tests step: runs tests that are already built, each in a process of its own, so a test that
# stops the program is one failed test and the others still run. A failed test is not run again.
#
#   Scripts/Run-Tests.zsh <list> <folder> <at once> <seconds>
#
# <list> holds the tests, one per line as `swift test list` prints them, each after an optional
# `<NAME>=<value> ` for its environment. <folder> gets, in the
# list's order whatever finished first: output.txt (everything they printed, under `== <test>`),
# passed-now.txt (function names), failed-ids.txt and failed-names.txt. A test that runs longer than
# <seconds> is stopped with all it started and has failed. It prints nothing; its output names tests
# of the sealed core.
#
# Tests whose function names stand in the file $FUGUE_OPTIMISED_NAMES, one per line, run from the
# optimised build in the folder $FUGUE_OPTIMISED_BUILD; the others from the usual one.

emulate -L zsh
setopt pipe_fail extended_glob

script=${0:A}

# Runs one test in a process group of its own; what it prints goes to <folder>/one/<number>.txt.
if [[ $1 == --one ]]; then
  folder=$2 seconds=$3 number=$4
  id=$(sed -n "${number}p" $folder/list.txt)
  if [[ $id == (#b)([A-Z_]##)=([^ ]##)\ (*) ]]; then export $match[1]=$match[2]; id=$match[3]; fi
  name=${${id##*/}%%\(*}
  pattern=${${${id//./\\.}//\(/\\(}//\)/\\)}
  output=$folder/one/$number.txt
  build=()
  if [[ -n $FUGUE_OPTIMISED_NAMES ]] && grep -qxF -- $name $FUGUE_OPTIMISED_NAMES; then
    build=(-c release --scratch-path $FUGUE_OPTIMISED_BUILD)
  fi
  perl -e '
    my $seconds = shift; my $child = fork();
    if ($child == 0) { setpgrp(0, 0); exec @ARGV; exit 127 }
    $SIG{ALRM} = sub { kill "KILL", -$child; print "Stopped after $seconds seconds.\n"; waitpid($child, 0); exit 124 };
    alarm $seconds; waitpid($child, 0); exit($? == 0 ? 0 : 1);
  ' $seconds swift test $build --skip-build --ignore-lock --disable-xctest --filter $pattern >| $output 2>&1
  succeeded=$(( $? == 0 ))
  # A filter that matches nothing also exits with 0, and so does a skipped test, so the output must name this
  # test as started or passed. Either will do: swift test now and then loses lines from the middle.
  if (( succeeded )) && grep -qE "Test $name\\(.*\\) (started|(with [0-9]+ test cases? )?passed)" $output; then : >| $folder/one/$number.passed; fi
  exit 0
fi

[[ -f $1 && -n $2 && $3 == <1-> && $4 == <1-> ]] \
  || { print -u2 "usage: Scripts/Run-Tests.zsh <list> <folder> <at once> <seconds>"; exit 2 }
list=$1 folder=$2 at_once=$3 seconds=$4
rm -rf $folder/one
mkdir -p $folder/one || exit 2
cp $list $folder/list.txt || exit 2
tests=(${(f)"$(<$list)"})
for file in output passed-now failed-ids failed-names; do : >| $folder/$file.txt; done
(( ${#tests} )) || exit 0

print -rl -- {1..${#tests}} | xargs -n 1 -P $at_once zsh $script --one $folder $seconds || exit 2

for number in {1..${#tests}}; do
  id=$tests[number]
  name=${${id##*/}%%\(*}
  { print -r -- "== $id"; cat $folder/one/$number.txt } >> $folder/output.txt
  if [[ -e $folder/one/$number.passed ]]; then
    print -r -- $name >> $folder/passed-now.txt
  else
    print -r -- $id >> $folder/failed-ids.txt
    print -r -- $name >> $folder/failed-names.txt
  fi
done
exit 0
