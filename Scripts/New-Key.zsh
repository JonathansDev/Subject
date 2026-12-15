#!/bin/zsh
# Make the current Phase's encryption key and store it in its only two places: this Mac's Keychain
# and the Phase repository's GitHub Secrets. The key is never printed and never an argument of a
# program other people's processes can see: `security -i` and `gh secret set` read it from a pipe.
#
#   Scripts/New-Key.zsh        (the Phase comes from Scripts/Phase; its repository must exist)

emulate -L zsh
setopt pipe_fail
unsetopt xtrace verbose

root=${0:A:h:h}
fail() { print -u2 -r -- "New key stopped: $1"; exit 1 }

phase=$(<$root/Scripts/Phase)
service="Fugue $phase Key"
repository=JonathansDev/$phase

gh repo view $repository --json name >/dev/null 2>&1 || fail "there is no repository $repository"
security find-generic-password -s "$service" >/dev/null 2>&1 \
  && fail "the Keychain already holds \"$service\"; replacing it would make earlier copies unreadable"

key=$(openssl rand -base64 32) || fail "openssl made no key"
print -r -- "add-generic-password -a Fugue -s \"$service\" -j \"AES-256-GCM key for the sealed core in $repository\" -w $key" \
  | security -i >/dev/null 2>&1 || fail "the Keychain refused the key"
stored=$(security find-generic-password -s "$service" -w 2>/dev/null)
[[ $stored == $key ]] || fail "the Keychain does not give the same key back"
print -r -- $key | gh secret set FUGUE_KEY --repo $repository >/dev/null || fail "GitHub refused the secret"
print "Stored \"$service\" in the Keychain and FUGUE_KEY in $repository."
