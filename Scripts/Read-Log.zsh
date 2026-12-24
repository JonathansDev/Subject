#!/bin/zsh
# Print the sealed full logs of one CI run in the current Phase repository. CI's public log shows only
# diagnostics and rule numbers; the full output is sealed under the label Log and kept as the run's
# artifacts, which open only with the Phase key in this Mac's Keychain.
#
#   Scripts/Read-Log.zsh <run id>      the id is the number at the end of the run's address

emulate -L zsh
setopt pipe_fail null_glob extended_glob

root=${0:A:h:h}
fail() { print -u2 -r -- "Read-Log stopped: $1"; exit 1 }
[[ $1 == <-> ]] || fail "give the run's id, a number"

phase=$(<$root/Scripts/Phase)
work=$(mktemp -d) || exit 1
trap 'rm -rf $work' EXIT
gh run download $1 --repo JonathansDev/$phase --dir $work >/dev/null || fail "could not download the run's artifacts"
# A run on main also keeps its result lists, sealed under another label for the next run to read.
logs=($work/**/*.sealed~*/(passed-now|measurements).sealed)
(( ${#logs} )) || fail "the run kept no sealed log"
for sealed in $logs; do
  security find-generic-password -s "Fugue $phase Key" -w 2>/dev/null \
    | swift $root/Scripts/Seal.swift open Log $sealed $work/open.txt || fail "could not open ${sealed:t}"
  print -r -- "==== ${sealed:t:r}"
  cat $work/open.txt
done
