#!/bin/zsh
# Open the sealed core in a public copy, so it can be built. The key comes in on standard input.
#
#   print -r -- "$FUGUE_KEY" | Scripts/Open-Core.zsh

emulate -L zsh
root=${0:A:h:h}
sealed=$root/Sealed/Core.sealed
[[ -e $sealed ]] || { print "No sealed core in this copy."; exit 0 }

work=$(mktemp -d) || exit 1
trap 'rm -rf $work' EXIT
swift $root/Scripts/Seal.swift open Core $sealed $work/core.tar || exit 1
tar -xf $work/core.tar -C $root || exit 1
print "Opened the sealed core."
