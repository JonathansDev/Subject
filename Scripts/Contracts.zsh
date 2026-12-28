#!/bin/zsh
# CI's Contracts step. Builds a scratch package in which each Contracts/<Module>.swift is the module
# and each Tests/<Module>Tests/Rules folder is its test target, then runs every rule test on its own.
# Every body in a contract stops the program, so every rule test must fail here: one that passes
# never reaches the module and proves nothing about it.
#
#   Scripts/Contracts.zsh <log file>
#
# CI's log is public. This prints only compiler diagnostics without their source lines and, for the
# test targets listed in Scripts/Core-Paths, only a test's spec and rule numbers. Everything the
# compiler and the tests print goes to the log file, which CI seals before keeping it.

emulate -L zsh
setopt pipe_fail extended_glob null_glob

root=${0:A:h:h}
log=$1
[[ -n $log ]] || { print -u2 "usage: Scripts/Contracts.zsh <log file>"; exit 2 }
: >| $log || exit 2

work=$(mktemp -d) || exit 2
trap 'rm -rf $work' EXIT
package=$work/Contracts

# Modules a Swift file imports from this repository.
imports() { # file
  local line
  local -a found
  for line in ${(f)"$(<$1)"}; do
    [[ $line == import\ Fugue[A-Za-z]# ]] && found+=(${line#import })
  done
  print -r -- ${(u)found}
}

quoted() { print -rn -- ${(j:, :)${(qqq)@}} }

targets=()
for contract in $root/Contracts/*.swift; do
  module=${contract:t:r}
  mkdir -p $package/Sources/$module && cp $contract $package/Sources/$module/ || exit 2
  targets+=("        .target(name: \"$module\", dependencies: [$(quoted $(imports $contract))], swiftSettings: settings),")
done
tested=()
for rules in $root/Tests/*Tests/Rules(/); do
  target=${rules:h:t}
  mkdir -p $package/Tests/$target && cp -R $rules $package/Tests/$target/ || exit 2
  uses=()
  for file in $rules/**/*.swift; do uses+=($(imports $file)); done
  targets+=("        .testTarget(name: \"$target\", dependencies: [$(quoted ${(u)uses})], swiftSettings: settings),")
  tested+=($target)
done
(( ${#tested} )) || { print "No Rules folder under Tests."; exit 1 }

print -l -- '// swift-tools-version: 6.2' 'import PackageDescription' '' \
  'let settings: [SwiftSetting] = [.strictMemorySafety(), .treatAllWarnings(as: .error)]' '' \
  'let package = Package(' '    name: "Contracts",' '    platforms: [.macOS(.v26)],' '    targets: [' \
  $targets '    ]' ')' >| $package/Package.swift

# Maps a scratch path back to the repository's own.
source_path() { # scratch path; the compiler may name it under /private
  local file=${${1#/private}#$package/}
  [[ $file == Sources/(#b)([^/]##)/* ]] && file=Contracts/$match[1].swift
  print -r -- $file
}

# Prints nothing for a path the public may read, else what may be said about it instead.
sealed_line() { # path in the repository
  local entry module
  for entry in ${(f)"$(<$root/Scripts/Core-Paths)"}; do
    [[ $1 == $entry || $1 == $entry/* ]] || continue
    module=${${${entry#*/}%%/*}%.swift}
    print -r -- "${module%Tests}: build error, details in the sealed log"
    return
  done
}

# Compiler diagnostics without the source lines the compiler prints under them, its colours and
# links, or the command lines of failed compiler runs.
# A line about a sealed file, or one that does not say which file it is about, keeps only that there is an error.
diagnostics() { # file
  local line hidden esc=$'\e'
  local -A seen
  for line in ${(f)"$(<$1)"}; do
    line=${line//${esc}\[[0-9;]#m/}
    line=${line//${esc}\]8;;[^${esc}]#${esc}\\/}
    line=${line#\`- }
    if [[ $line == (#b)(/[^:]##.swift)(:<->:<->: (error|warning|note): *) ]]; then
      line=$(source_path $match[1])$match[2]
      hidden=$(sealed_line ${line%%:*})
      line=${hidden:-$line}
    elif [[ $line == macro\ expansion\ [^:]##:<->:<->:\ (error|warning):\ * ]]; then
      line="error in a macro expansion, details in the sealed log"
    elif [[ $line == (#b)error:\ SwiftCompile\ *\ (/[^ ]##.swift)\ failed* ]]; then
      line=$(source_path $match[1])
      hidden=$(sealed_line $line)
      line=${hidden:-"error: could not compile $line"}
    elif [[ $line == error:\ * ]]; then
      line=${line%% Command line:*}
    else
      continue
    fi
    (( ${+seen[$line]} )) && continue
    seen[$line]=1
    print -r -- $line
  done
}

{ print "== Package.swift"; cat $package/Package.swift; print "== Build" } >> $log
swift build --package-path $package --build-tests >| $work/build.txt 2>&1
built=$?
cat $work/build.txt >> $log
if (( built )); then
  print "The contracts and the rule tests do not compile:"
  diagnostics $work/build.txt
  exit 1
fi
print "The contracts and the rule tests compile."

swift test list --package-path $package --skip-build >| $work/list.txt 2>&1
listed=$?
{ print "== Test list"; cat $work/list.txt } >> $log
(( listed )) && { print "Could not list the tests; the sealed log says why."; exit 1 }
tests=(${(M)${(f)"$(<$work/list.txt)"}:#[A-Za-z]##Tests.*/*})
(( ${#tests} )) || { print "No tests were listed; the sealed log says why."; exit 1 }

sealed=()
for core_path in ${(f)"$(<$root/Scripts/Core-Paths)"}; do
  [[ $core_path == Tests/(#b)([^/]##) ]] && sealed+=($match[1])
done
specs=(${${(M)${(f)"$(<$root/Coverage/Rules.txt)"}:#[A-Za-z]##:*}%%:*})

# "FugueText rules 3, 4" from fugueTextR3R4RoundTrip, so a sealed test's name stays out of the log.
rule_label() { # function name
  local name=$1 spec best= prefix rest
  local -a numbers
  for spec in $specs; do
    prefix=${(L)spec[1]}${spec[2,-1]}
    [[ $name == ${prefix}R<->* && ${#spec} -gt ${#best} ]] && best=$spec
  done
  [[ -n $best ]] || { print -rn -- "a test without a rule number"; return }
  rest=${name#${(L)best[1]}${best[2,-1]}}
  while [[ $rest == (#b)R(<->)(|[^0-9]*) ]]; do
    numbers+=($match[1])
    rest=${rest#R$match[1]}
  done
  (( ${#numbers} > 1 )) && print -rn -- "$best rules ${(j:, :)numbers}" || print -rn -- "$best rule $numbers"
}

# The tests of real files are off without one; any text will do to show that they reach the contract.
print -l one two > $work/corpus.txt
export FUGUE_CORPUS=$work/corpus.txt

# What every body in Contracts/*.swift stops the program with.
contract_stop='This is a contract, not the module.'
failures=0
typeset -A counted
for id in $tests; do
  target=${id%%.*}
  function_name=${${id##*/}%%\(*}
  (( counted[$target]++ ))
  if (( ${sealed[(Ie)$target]} )); then
    label="$(rule_label $function_name) (test ${counted[$target]} of $target)"
  else
    label=$id
  fi
  pattern=${${${id//./\\.}//\(/\\(}//\)/\\)}
  swift test --package-path $package --skip-build --disable-xctest --filter $pattern >| $work/test.txt 2>&1
  passed=$(( $? == 0 ))
  { print "== $id"; cat $work/test.txt } >> $log
  # A parameterized test whose arguments come from a contract stops before it starts.
  output=$(<$work/test.txt)
  if [[ $output != *"Test $function_name("*") started"* && ( $passed == 1 || $output != *"Fatal error: $contract_stop"* ) ]]; then
    print "Did not run: $label"
    (( failures++ ))
  elif (( passed )); then
    print "Passes against the contracts: $label"
    (( failures++ ))
  fi
done

for target in ${(ko)counted}; do
  print "$target: ${counted[$target]} rule tests run against the contracts."
done
if (( failures )); then
  print "$failures rule tests did not fail as they should; the sealed log has their output."
  exit 1
fi
print "Every rule test fails against the contracts."
