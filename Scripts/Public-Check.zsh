#!/bin/zsh
# Stops anything public from naming what the sealed core hides: the core's test functions and source
# files, and the modules of later Phases. Publish.zsh runs it on the copy before pushing, and CI runs
# it on every artifact before uploading. A sealed file is skipped, since only the key opens it.
#
#   Scripts/Public-Check.zsh <file or folder>...
#   Scripts/Public-Check.zsh --names <file>      only write the names there, one per line; CI encrypts
#                                                that file and looks for them in the run's own log
#
# It reads the names from this checkout, so it runs where the core is open. It prints each file that
# names one and how many, never the names, because its own output may be public.

emulate -L zsh
setopt extended_glob pipe_fail

root=${0:A:h:h}
fail() { print -u2 -r -- "Public check stopped: $1"; exit 2 }
(( $# )) || fail "name at least one file or folder"

names=()
for entry in ${(f)"$(<$root/Scripts/Core-Paths)"}; do
  for file in $root/$entry(N.) $root/$entry/**/*.swift(N.); do
    [[ $file == *.swift ]] || continue
    case $entry in
      Tests/*)
        # A test function is the first `func` at or after an `@Test` line.
        names+=(${(f)"$(awk '/@Test/ { t = 1 } t && match($0, /func [A-Za-z_][A-Za-z0-9_]*/) {
          print substr($0, RSTART + 5, RLENGTH - 5); t = 0 }' $file)"}) ;;
      # Contract and benchmark files are named after targets, which Package.swift names in public.
      Sources/*) names+=(${file:t:r}) ;;
    esac
  done
done
[[ -f $root/Scripts/Layers.json ]] || fail "Scripts/Layers.json is missing; open the core first"
for module in ${(f)"$(jq -r 'keys[]' $root/Scripts/Layers.json)"}; do
  [[ -d $root/Sources/$module ]] || names+=($module)
done
names=(${(u)names})
(( ${#names} )) || fail "found no names to look for; open the core first"
if [[ $1 == --names ]]; then
  [[ -n $2 ]] || fail "--names needs a file"
  print -rl -- $names > $2 || exit 2
  exit 0
fi

list=$(mktemp) || exit 2
trap 'rm -f $list' EXIT
print -rl -- $names > $list

found=0
for target in "$@"; do
  [[ -e $target ]] || fail "$target does not exist"
  for file in $target(N.) $target/**/*(N.D); do
    [[ $file == */.git/* ]] && continue
    [[ $(head -c 11 $file) == $'FUGUESEAL1\n' ]] && continue
    count=$(grep -cwF -f $list $file || true)
    if (( count )); then
      print -r -- "${file#$target/}: $count line(s) name what the sealed core hides"
      found=1
    fi
  done
done
(( found )) && exit 1
print "No public file names what the sealed core hides."
