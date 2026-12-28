#!/bin/zsh
# Copy the current commit to the current Phase's public repository, where CI runs. The paths in
# Scripts/Core-Paths go into one sealed file and the instruction files for agents stay out.
#
#   Scripts/Publish.zsh                  push the copy to the branch of the same name
#   Scripts/Publish.zsh --merge          also open or update its pull request into main, which
#                                        starts the larger checks that run before a merge
#   Scripts/Publish.zsh --copy <folder>  only write the copy into a new folder, push nothing
#
# The copy's title names the commit it came from; Git's pre-push hook on this Mac looks for that
# title, with green CI, before it lets code into the private repository's main.

emulate -L zsh
setopt pipe_fail extended_glob

root=${0:A:h:h}
private=(GEMINI.md CLAUDE.md)
fail() { print -u2 -r -- "Publish stopped: $1"; exit 1 }

merge=0 folder=
case $1 in
  '') ;;
  --merge) merge=1 ;;
  --copy) folder=$2; [[ -n $folder && ! -e $folder ]] || fail "--copy needs a folder that does not exist yet" ;;
  *) fail "unknown option $1" ;;
esac

phase=$(<$root/Scripts/Phase)
repository=JonathansDev/$phase
[[ -z $(git -C $root status --porcelain) ]] || fail "commit your changes first; only a commit is copied"
commit=$(git -C $root rev-parse --short=12 HEAD) || fail "no commit to copy"
branch=$(git -C $root branch --show-current)
[[ -n $branch ]] || fail "not on a branch"

work=$(mktemp -d) || exit 1
trap 'rm -rf $work' EXIT
copy=$work/copy
mkdir $copy
git -C $root archive HEAD | tar -xf - -C $copy || fail "could not read the commit"
rm -rf $copy/$^private

core=()
for path_in_core in ${(f)"$(<$root/Scripts/Core-Paths)"}; do
  # A core path that was renamed or left out of the copy would go out readable, so it stops here.
  [[ -e $copy/$path_in_core ]] || fail "Scripts/Core-Paths names $path_in_core, which this commit does not hold"
  core+=($path_in_core)
done
if (( ${#core} )); then
  COPYFILE_DISABLE=1 tar -cf $work/core.tar -C $copy $core || fail "could not pack the core"
  mkdir -p $copy/Sealed
  security find-generic-password -s "Fugue $phase Key" -w 2>/dev/null \
    | swift $root/Scripts/Seal.swift seal Core $work/core.tar $copy/Sealed/Core.sealed \
    || fail "could not seal the core"
  rm -rf $copy/$^core
fi
zsh $root/Scripts/Public-Check.zsh $copy || fail "the copy names what the sealed core hides"

if [[ -n $folder ]]; then
  mv $copy $folder && print "Wrote the copy of $commit to $folder."
  exit
fi

public=$work/public
# History without file contents, so the script can tell whether the branch already holds main.
git clone --quiet --filter=blob:none --no-single-branch https://github.com/$repository.git $public 2>/dev/null \
  || fail "could not clone $repository"
if git -C $public rev-parse --verify --quiet origin/main >/dev/null; then
  [[ $branch == main ]] && fail "the public main changes only through a pull request; work on a branch"
  start=origin/main
  git -C $public rev-parse --verify --quiet origin/$branch >/dev/null && start=origin/$branch
  git -C $public checkout --quiet -B $branch $start || fail "could not switch to $branch"
  # A branch made before main moved would conflict with it on the sealed core, and GitHub runs
  # no checks on a conflicting pull request. Recording main as a second parent, while the copy
  # below decides every file, makes main part of the branch without changing what is copied.
  if ! git -C $public merge-base --is-ancestor origin/main HEAD; then
    git -C $public merge --quiet --no-commit --strategy ours origin/main >/dev/null \
      || fail "could not record main in $branch"
  fi
else
  [[ $branch == main ]] || fail "$repository is empty; its first copy comes from main"
  git -C $public checkout --quiet -B main || fail "could not start main"
fi
rsync -a --delete --exclude /.git $copy/ $public/ || fail "could not lay out the copy"

author=$(git -C $root log -1 --format='%(trailers:key=Co-Authored-By,separator=%x0A)')
[[ $author == 'Co-Authored-By: '* && $author != *$'\n'* ]] || fail "the commit lacks one Co-Authored-By line"
print -l -- "Chore: Copy Fugue at $commit" '' \
  'CI checks this version before it joins main.' '' \
  'Changed the files to this version, with the text core sealed' '' \
  $author > $work/message
git -C $public add -A || fail "could not add the files"
git -C $public commit --quiet -F $work/message || fail "could not commit the copy"
git -C $public push --quiet origin HEAD:refs/heads/$branch || fail "could not push the copy"
print "Pushed $commit to https://github.com/$repository/tree/$branch"

(( merge )) || exit 0
number=$(gh pr list --repo $repository --head $branch --base main --state open --json number --jq '.[0].number // empty') \
  || fail "could not list pull requests"
if [[ -n $number ]]; then
  gh pr edit $number --repo $repository --title "Fugue at $commit" >/dev/null || fail "could not update the pull request"
  print "Updated https://github.com/$repository/pull/$number"
else
  gh pr create --repo $repository --head $branch --base main --title "Fugue at $commit" \
    --body 'A copy of the framework, checked by CI before it joins main.' || fail "could not open the pull request"
fi
