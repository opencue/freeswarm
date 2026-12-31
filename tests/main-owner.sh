#!/usr/bin/env bash
# Who repairs a broken main: `fcc-worker main` and the status line. Only records in a folder: no Claude, no network.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR=$bin FCC_LANG=en FCC_GALLERY=off GIT_CONFIG_GLOBAL="$tmp/gitconfig"
export NO_COLOR=1 COLUMNS=160 LC_ALL=C.UTF-8 XDG_STATE_HOME="$tmp/state"
unset FCC_HOME FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE FCC_HUD_ALL CLAUDE_CONFIG_DIR
printf '[user]\n name = t\n email = t@t\n' > "$tmp/gitconfig"
printf '#!/bin/sh\n' > "$tmp/claude"; chmod +x "$tmp/claude"; export FCC_CLAUDE_BIN="$tmp/claude" PATH="$tmp:$PATH"
health=$tmp/state/gitguardex/main-health beats=$tmp/jobs/.windows claims=$tmp/jobs/.main
mkdir -p "$health" "$beats" "$tmp/.claude"
# Without a refresh interval the status line removes the heartbeat of its window: keep the ones set here.
echo '{"statusLine":{"refreshInterval":10}}' > "$tmp/.claude/settings.json"
fail() { echo "FAIL: $*"; exit 1; }
git init -q "$tmp/repo"; git -C "$tmp/repo" commit -q --allow-empty -m one; sha=$(git -C "$tmp/repo" rev-parse HEAD)
git -C "$tmp/repo" worktree add -q "$tmp/tree" -b side
git init -q "$tmp/else"; git -C "$tmp/else" commit -q --allow-empty -m other; else_sha=$(git -C "$tmp/else" rev-parse HEAD)
record() { printf '{"base":"%s","status":"%s","kind":"%s","owner":"%s","updatedAt":%s}\n' "$1" "$2" "${3:-tests}" "${4:-repair}" \
  "$(($(date +%s) - ${5:-0}))000" > "$health/$1.json"; }   # COMMIT STATUS [KIND OWNER AGE]
main() { local who=$1 dir=$2; shift 2; (cd "$dir" && FCC_SESSION_ID=$who "$bin/fcc-worker" main "$@" 2>&1); }  # SESSION DIR ARG…
refused() { local want=$1 out rc=0; shift; out=$(main "$@") || rc=$?; [[ $rc == "$want" ]] || fail "exit $rc, not $want: $* → $out"; printf '%s' "$out"; }
hud() { printf '{"session_id":"%s","workspace":{"current_dir":"%s"}}' "$1" "$2" | "$bin/claude-fcc-hud"; }   # SESSION DIR
top() { printf '{"session_id":"*"}' | FCC_HUD_ALL=1 "$bin/claude-fcc-hud"; }
beat() { touch -d "$2 seconds ago" "$beats/$(printf %s "$1" | sha256sum | cut -c1-32)"; }   # SESSION AGE
reset() { rm -rf "$claims" "$health"/*.json "$beats"/*; record "$sha" MAIN_BLOCKED tests repair 100; }
line="tests · ${sha:0:8} · repair"

# No fault: nothing is written.
[[ $(refused 1 aaaa1111 "$tmp/repo") == *'no fault'* ]] || fail "no fault, show"
refused 1 aaaa1111 "$tmp/repo" take >/dev/null; refused 1 aaaa1111 "$tmp/repo" drop >/dev/null
record "$sha" RECHECK; refused 1 aaaa1111 "$tmp/repo" take >/dev/null
record "$sha" READY; refused 1 aaaa1111 "$tmp/repo" take >/dev/null
[[ ! -e $claims ]] || fail "written without a fault"
mkdir "$tmp/plain"; refused 2 aaaa1111 "$tmp/plain" take >/dev/null
reset
rc=0; out=$(cd "$tmp/repo" && "$bin/fcc-worker" main take 2>&1) || rc=$?
[[ $rc == 2 && $out == *'no session'* && ! -e $claims ]] || fail "no session: $rc $out"
(cd "$tmp/repo" && "$bin/fcc-worker" main) | grep -q 'nobody is repairing' || fail "show needs no session"
refused 2 aaaa1111 "$tmp/repo" take extra >/dev/null; refused 2 aaaa1111 "$tmp/repo" drop --force >/dev/null

# A claim that cannot be written is an error, not "no fault".
mkdir -p "$tmp/jobs"; : > "$claims"; refused 2 aaaa1111 "$tmp/repo" take >/dev/null; rm "$claims"

# Nobody: the line offers the command, only where it fits whole.
[[ $(hud bbbb2222 "$tmp/repo") == "⚠ main is broken · $line · fcc-worker main take" ]] || fail "offer: $(hud bbbb2222 "$tmp/repo")"
[[ $(FCC_LANG=hu hud bbbb2222 "$tmp/repo") == "⚠ a main hibás · tesztek · ${sha:0:8} · repair · fcc-worker main take" ]] || fail "offer, Hungarian"
[[ $(COLUMNS=56 hud bbbb2222 "$tmp/repo") == "⚠ main is broken · $line" ]] || fail "narrow: $(COLUMNS=56 hud bbbb2222 "$tmp/repo")"

# Take, from a worktree: one claim for the repository.
[[ $(main aaaa1111 "$tmp/tree" take) == *'yours: tree aaaa'* ]] || fail "take"
grep -qx "commit=$sha" "$claims"/[0-9a-f]* && grep -q '^at=[0-9]' "$claims"/[0-9a-f]* || fail "record: $(cat "$claims"/*)"
[[ $(hud aaaa1111 "$tmp/repo") == "🔧 you are repairing main · $line" ]] || fail "mine: $(hud aaaa1111 "$tmp/repo")"
[[ $(FCC_LANG=hu hud aaaa1111 "$tmp/repo") == "🔧 te javítod a main hibáját · "* ]] || fail "mine, Hungarian"
[[ $(hud bbbb2222 "$tmp/repo") == "🔧 repairing: tree aaaa · $line" ]] || fail "theirs: $(hud bbbb2222 "$tmp/repo")"
[[ $(FCC_LANG=hu hud bbbb2222 "$tmp/repo") == "🔧 javítja: tree aaaa · "* ]] || fail "theirs, Hungarian"
[[ $(top) == *"MAIN_BLOCKED · ${sha:0:8} · tests · repair · 🔧 repairing: tree aaaa" ]] || fail "top: $(top)"
[[ $(main bbbb2222 "$tmp/repo") == *'repairing: tree aaaa'* && $(main aaaa1111 "$tmp/repo") == *'(this window)'* ]] || fail "show"
# Unknown (no heartbeat) and open windows keep it; --force takes it.
out=$(refused 2 bbbb2222 "$tmp/repo" take); [[ $out == *'tree aaaa'* && $out == *--force* ]] || fail "unknown: $out"
refused 2 bbbb2222 "$tmp/repo" drop >/dev/null
beat aaaa1111 30; refused 2 bbbb2222 "$tmp/repo" take >/dev/null
main bbbb2222 "$tmp/repo" take --force >/dev/null; grep -qx session=bbbb2222 "$claims"/* || fail "--force"
main bbbb2222 "$tmp/repo" drop >/dev/null; [[ $(hud aaaa1111 "$tmp/repo") == *'main take' ]] || fail "drop"
refused 1 bbbb2222 "$tmp/repo" drop >/dev/null
# A closed window: ignored, and taken without --force.
main aaaa1111 "$tmp/repo" take >/dev/null; beat aaaa1111 700
[[ $(hud bbbb2222 "$tmp/repo") == *'main take' && $(top) != *repairing* ]] || fail "closed window on a HUD"
main bbbb2222 "$tmp/repo" take >/dev/null || fail "closed window not taken"
echo "ok: take, drop, open, unknown and closed windows"

# A newly broken commit keeps the claim; a main that was good since, or 4 hours, ends it.
reset; main aaaa1111 "$tmp/repo" take >/dev/null
git -C "$tmp/repo" commit -q --allow-empty -m two; two=$(git -C "$tmp/repo" rev-parse HEAD)
record "$two" MAIN_BLOCKED typecheck next
[[ $(hud bbbb2222 "$tmp/repo") == "🔧 repairing: repo aaaa · typecheck · ${two:0:8} · next" ]] || fail "new commit: $(hud bbbb2222 "$tmp/repo")"
sed -i "s/^at=.*/at=$(($(date +%s) - 9000))/" "$claims"/[0-9a-f]*
record "$sha" READY gate x 8000   # older than a record counts as a fault, yet newer than the claim
[[ $(hud bbbb2222 "$tmp/repo") == *'main take' && $(top) != *repairing* ]] || fail "READY did not end it: $(hud bbbb2222 "$tmp/repo")"
record "$sha" READY gate x 9500
[[ $(hud bbbb2222 "$tmp/repo") == *'repo aaaa'* ]] || fail "a READY before the claim ended it"
record "$else_sha" READY gate x 0; rm "$health/$sha.json"
[[ $(hud bbbb2222 "$tmp/repo") == *'repo aaaa'* ]] || fail "READY of another repository ended it"
sed -i "s/^at=.*/at=$(($(date +%s) - 14500))/" "$claims"/[0-9a-f]*
[[ $(hud bbbb2222 "$tmp/repo") == *'main take' ]] || fail "4 hours"
main bbbb2222 "$tmp/repo" take >/dev/null || fail "old claim not taken"
# The record of the fault is gone: the window can still give its claim back.
rm "$health"/*.json; main bbbb2222 "$tmp/repo" drop >/dev/null || fail "drop without a fault"
echo "ok: ends of a claim"

# Another repository has its own claim.
reset; record "$else_sha" MAIN_BLOCKED tests theirs
main aaaa1111 "$tmp/repo" take >/dev/null
[[ $(hud bbbb2222 "$tmp/else") == *'main take' ]] || fail "claim of another repository"
main bbbb2222 "$tmp/else" take >/dev/null || fail "other repository refused"
# AUTO_FIXING stays as it is.
record "$sha" AUTO_FIXING
[[ $(hud bbbb2222 "$tmp/repo") == "🔧 main is being repaired · $line" ]] || fail "AUTO_FIXING: $(hud bbbb2222 "$tmp/repo")"

# Two at once: exactly one wins.
for i in {1..20}; do
  reset
  main aaaa1111 "$tmp/repo" take >/dev/null & a=$!; main bbbb2222 "$tmp/repo" take >/dev/null & b=$!
  ra=0; wait $a || ra=$?; rb=0; wait $b || rb=$?
  [[ $ra$rb == 02 || $ra$rb == 20 ]] || fail "two at once, round $i: $ra $rb"
done
echo "ok: repositories and two at once"

# Hostile text of records and claims: one line, within the width, nothing runs.
reset; long=$(printf 'w%.0s' {1..80})
record "$sha" MAIN_BLOCKED '\u001b[31m\nkind' '$(touch '"$tmp"'/pwned)\u0007\u2028x'
mkdir "$tmp/$long"; git -C "$tmp/repo" worktree add -q "$tmp/$long/$long" -b long
main 'cc$(id)' "$tmp/$long/$long" take >/dev/null
for w in 34 60 200; do
  for who in bbbb2222 'cc$(id)'; do
    out=$(COLUMNS=$w hud "$who" "$tmp/repo")
    [[ -n $out && $out != *$'\n'* && $out != *$'\e'* && $out != *$'\a'* ]] && (( ${#out} <= w - 4 )) || fail "width $w: $out"
  done
done
out=$(COLUMNS=60 hud bbbb2222 "$tmp/repo"); [[ $out == *"cc\$("*"${sha:0:8}"* ]] || fail "a long name cut the commit: $out"
f=$(echo "$claims"/[0-9a-f]*)
for bad in 'at=nan' 'at=1e999' 'at=x' 'session='; do
  cp "$f" "$tmp/keep"; sed -i "s/^${bad%%=*}=.*/$bad/" "$f"
  [[ $(hud bbbb2222 "$tmp/repo") == *'main is broken'* ]] || fail "claim with $bad"
  cp "$tmp/keep" "$f"
done
printf 'session=x\nat=%s\nlabel=\033]0;t\007 $(touch %s/pwned)\nrepo=/nowhere\n' "$(date +%s)" "$tmp" > "$f"
out=$(hud bbbb2222 "$tmp/repo"); [[ $out != *$'\e'* && $out != *$'\a'* && $out != *$'\n'* ]] || fail "hostile label: $out"
out=$(refused 2 bbbb2222 "$tmp/repo" take); [[ $out != *$'\e'* && $out != *$'\a'* ]] || fail "hostile label, command: $out"
rm "$f"; mkfifo "$f"; timeout 10 bash -c "cd '$tmp/repo' && '$bin/fcc-worker' main" >/dev/null || fail "a pipe under the claim stops the command"
[[ ! -e $tmp/pwned ]] || fail "record text ran"
echo "ok: main owner"
