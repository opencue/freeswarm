#!/usr/bin/env bash
# fcc-logins: what it lends to a server, with a stand-in for ssh that runs the far side in a folder of its own.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL $*"; exit 1; }
mkdir -p "$tmp/bin" "$tmp/far/workers/claude-home-own"; echo own > "$tmp/far/workers/claude-home-own/.credentials.json"
printf '#!/bin/bash\nexec env HOME=%q PATH=/usr/bin:/bin bash -c "${@: -1}"\n' "$tmp/far" > "$tmp/bin/ssh"; chmod +x "$tmp/bin/ssh"
export PATH=$tmp/bin:$PATH FCC_CLAUDE_ACCOUNTS=$tmp/accounts
login() { mkdir -p "$FCC_CLAUDE_ACCOUNTS/$1"; printf '{"claudeAiOauth":{"accessToken":"tok-%s","refreshToken":"REFRESH","expiresAt":%s000}}' "$1" "$(($(date +%s) + $2))" > "$FCC_CLAUDE_ACCOUNTS/$1/.credentials.json"; }
login good 7200; login ends 60; login own 7200
out=$("$here/bin/fcc-logins" push box); far=$tmp/far/workers
[[ $(cat "$far/claude-home-good/.credentials.json") == *tok-good* ]] || fail "a valid login is lent: $out"
! grep -rq REFRESH "$far" || fail "the refresh token stays here"
[[ $(stat -c %a "$far/claude-home-good/.credentials.json") == 600 ]] || fail "only the owner reads it"
[[ ! -e $far/claude-home-ends ]] || fail "a token that ends soon is not sent"
[[ $(cat "$far/claude-home-own/.credentials.json") == own ]] || fail "a login of the server's own is left alone"
[[ $out$("$here/bin/fcc-logins" list) != *tok-* ]] || fail "no token in the output"
[[ $out != *"lent:"*own* ]] || fail "a login left alone is not called lent: $out"
for only in "--only" "--only nobody" "--only ,"; do
  # shellcheck disable=SC2086
  ! "$here/bin/fcc-logins" push box $only > /dev/null 2>&1 || fail "$only is refused"
  [[ -e $far/claude-home-good/.credentials.json ]] || fail "$only takes nothing away"
done
login other 7200; "$here/bin/fcc-logins" push box > /dev/null
"$here/bin/fcc-logins" push --only GOOD box > /dev/null || fail "capitals in a name do not matter"
[[ -e $far/claude-home-other/.credentials.json ]] || fail "--only leaves the other lent logins there"
! FCC_CLAUDE_ACCOUNTS=$tmp/nowhere "$here/bin/fcc-logins" push box > /dev/null 2>&1 || fail "no accounts folder is an error"
[[ -e $far/claude-home-good/.credentials.json ]] || fail "no accounts folder takes nothing away"
cp "$FCC_CLAUDE_ACCOUNTS/good/.credentials.json" "$tmp/good"; echo '{"claudeAi' > "$FCC_CLAUDE_ACCOUNTS/good/.credentials.json"
"$here/bin/fcc-logins" push box > /dev/null 2>&1; [[ $(cat "$far/claude-home-good/.credentials.json") == *tok-good* ]] || fail "a file that cannot be read now takes nothing away"
cp "$tmp/good" "$FCC_CLAUDE_ACCOUNTS/good/.credentials.json"
# Signed in there by hand after a loan: from then on it is the server's own, whether the account is still here or not.
login later 7200; "$here/bin/fcc-logins" push box > /dev/null; echo '{"claudeAiOauth":{"accessToken":"mine","refreshToken":"MINE"}}' > "$far/claude-home-later/.credentials.json"
"$here/bin/fcc-logins" push box > /dev/null; grep -q MINE "$far/claude-home-later/.credentials.json" || fail "a later login of the server is not overwritten"
rm -r "$FCC_CLAUDE_ACCOUNTS/later"; "$here/bin/fcc-logins" push box > /dev/null; grep -q MINE "$far/claude-home-later/.credentials.json" || fail "a later login of the server is not taken away"
rm -r "$FCC_CLAUDE_ACCOUNTS/good"; "$here/bin/fcc-logins" push box > /dev/null
[[ ! -e $far/claude-home-good/.credentials.json && -e $far/claude-home-own/.credentials.json ]] || fail "a login that is gone here is taken away there"
echo ok
