# What CI's jobs share. A step sources it with `source Scripts/CI-Helpers.zsh` from the repository's
# root; it needs RUNNER_TEMP, and SPECS in the jobs that judge specs.

setopt extended_glob
log=$RUNNER_TEMP/Checks.log

dev_frameworks=$(xcode-select -p)/Platforms/MacOSX.platform/Developer/Library/Frameworks
testing_build_flags=()
if [[ -d $dev_frameworks ]]; then
  testing_build_flags=(-Xswiftc -F -Xswiftc "$dev_frameworks" -Xlinker -F -Xlinker "$dev_frameworks")
fi

# Prints only compiler diagnostics (file:line:column: error|warning: message) and top-level
# error lines, never source snippets. Any diagnostic referencing Scripts/Core-Paths prints only
# "<Module>: build error, details in the sealed log".
filter_build_diagnostics() { # file
  local file=$1 line esc=$'\e' entry mod matched_core
  local -a core_entries=(${(f)"$(<Scripts/Core-Paths)"})
  local -A seen
  while IFS= read -r line; do
    line=${line//${esc}\[[0-9;]#m/}
    line=${line//${esc}\]8;;[^${esc}]#${esc}\\/}
    line=${line#\`- }
    line=${line#"${line%%[![:space:]]*}"}
    line=${line//\/private${PWD}\//}
    line=${line//${PWD}\//}
    if [[ $line != (#b)([^ ]##.swift):<->:<->:\ (error|warning):\ * && $line != error:\ * ]]; then
      continue
    fi
    line=${line%% Command line:*}
    matched_core=
    for entry in $core_entries; do
      [[ -z $entry ]] && continue
      if [[ $line == $entry || $line == $entry/* || $line == $entry:* || $line == *" $entry/"* || $line == *" $entry:"* || $line == *"'$entry/"* || $line == *"\"$entry/"* ]]; then
        matched_core=$entry
        break
      fi
    done
    if [[ -n $matched_core ]]; then
      mod=${matched_core#*/}
      mod=${mod%%/*}
      mod=${mod%.swift}
      mod=${mod%Tests}
      line="$mod: build error, details in the sealed log"
    fi
    (( ${+seen[$line]} )) && continue
    seen[$line]=1
    print -r -- $line
  done < "$file"
  return 0
}

# Runs a build command. Its whole output goes to the log file that CI seals; a failure prints
# filtered diagnostics only, with sealed core paths redacted to module names.
quiet_build() { # label command...
  local label=$1 out=$RUNNER_TEMP/build-output.txt
  shift
  print "== $label" >> $log
  if "$@" > $out 2>&1; then
    cat $out >> $log
    return 0
  fi
  cat $out >> $log
  print "$label failed:"
  filter_build_diagnostics $out
  return 1
}

# The specs whose modules Scripts/Core-Paths seals.
sealed_specs() {
  local line
  for line in ${(f)"$(<Scripts/Core-Paths)"}; do
    if [[ $line == Tests/(#b)([A-Za-z]##)Tests ]]; then print -r -- $match[1]; fi
  done
  return 0
}

# The folders of Scripts/Core-Paths that hold sources.
sealed_folders() {
  local line
  for line in ${(f)"$(<Scripts/Core-Paths)"}; do
    if [[ $line == (Sources|Apps)/* ]]; then print -r -- $line; fi
  done
  return 0
}

# The test targets listed in Scripts/Core-Paths.
sealed_test_targets() {
  local line
  for line in ${(f)"$(<Scripts/Core-Paths)"}; do
    if [[ $line == Tests/(#b)([^/]##) ]]; then print -r -- $match[1]; fi
  done
  return 0
}

# --sealed <Spec> for every sealed spec, in the array sealed_flags.
sealed_flags=()
for spec in $(sealed_specs); do sealed_flags+=(--sealed $spec); done

# --gate <Spec> for every spec this run must bring to its end, in the array gate_flags.
gate_flags=()
for spec in ${=SPECS}; do gate_flags+=(--gate $spec); done

# Runs a FugueCI command on every module folder. A sealed module's findings go only to the log
# file; the public log gets their number.
check_folders() { # command
  local command=$1 folder output line failures=0
  local -a sealed=($(sealed_folders))
  for folder in Sources/*(/N) Apps/*(/N); do
    if output=$($FUGUE_CI $command $folder); then continue; fi
    failures=1
    { print "== $command $folder"; print -r -- $output } >> $log
    if (( ${sealed[(Ie)$folder]} )); then
      print "$folder: ${#${(f)output}} findings; the sealed log lists them."
    else
      for line in ${(f)output}; do print -r -- "$folder/$line"; done
    fi
  done
  return $failures
}
