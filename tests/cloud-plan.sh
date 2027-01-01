#!/usr/bin/env bash
# What of an account's week can still be used before it begins anew, and how often the same test runs again. Claude is a fake and
# GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp"/*/.cloud/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_MACHINES FCC_CLOUD_TESTS FCC_CLOUD_TESTS_DAY
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_SESSIONS=90 FAKE=$tmp
export FCC_CLOUD_DAY=0-24   # the hour of this test does not matter
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN CODEX_THREAD_ID FCC_OPUS_JUDGE
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
real=$(command -v date)
cat > "$tmp/date" <<STUB
#!/usr/bin/env bash
[[ "\$*" != +%s || ! -s $tmp/clock ]] || exec cat "$tmp/clock"
exec "$real" "\$@"
STUB
chmod +x "$tmp/claude" "$tmp/date"
cloud=$tmp/hand/.cloud now=1800000000
clock() { now=$((now + $1)); echo "$now" > "$tmp/clock"; }
clock 0
git init -q --bare "$tmp/hub.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
one=$tmp/.claude-accounts/one
signed() {  # FOLDER UUID
  mkdir -p "$1"; echo private-token > "$1/.credentials.json"
  printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"%s","organizationUuid":"o"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$2" "$repo" > "$1/.claude.json"
}
signed "$one" private-a
A=$(printf '%so' private-a | sha256sum | cut -c1-16)
sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
lib() { bash -c 'set -u; . "$1"; shift; eval "$*"' "$src/fcc-cloud" "$tmp/lib.sh" "$@"; }
plan() { echo "5 $((now + 3600)) $1 $2" > "$cloud/.plan/$A"; }   # WEEK UNTIL
kept() { cat "$cloud/.plan/.week-$A" 2> /dev/null; }
fresh() { rm -rf "$tmp/hand"; mkdir -p "$cloud/.plan"; }
see() { lib "NOW=\$(date +%s); plan_use $A"; }

# A line only when the figure changes, 200 at most, and a new week drops them all.
fresh; until=$((now + 500000))
plan 10 $until; see; clock 60; see; [[ $(kept) == "$((now - 60)) 10" ]] || fail "the same figure twice: $(kept)"
clock 60; plan 12 $until; see; [[ $(kept) == *$'\n'"$now 12" && $(kept | wc -l) == 2 ]] || fail "a change: $(kept)"
seq 1 300 | awk -v t=$((now - 400)) '{ print t + $1, 12 }' > "$cloud/.plan/.week-$A"; clock 60; plan 13 $until; see
[[ $(kept | wc -l) == 200 && $(kept | tail -n 1) == "$now 13" ]] || fail "not 200: $(kept | wc -l)"
clock 60; plan 2 $((until + 604800)); see; [[ $(kept) == "$now 2" ]] || fail "a lower figure: $(kept | wc -l)"
echo "$((now - 700000)) 1" > "$cloud/.plan/.week-$A"; see; [[ $(kept) == "$now 2" ]] || fail "a line of the week before: $(kept)"
echo "ok: the figures of the week are kept"

# 82 % used, 10 hours left, a working day: 13 can still be used up to the limit of 95.
says() { bash "$src/fcc-cloud" accounts > "$tmp/out"; grep 'can still be used' "$tmp/out" || true; }
fresh; until=$((now + 36000)); plan 82 $until; at=$(date -d "@$until" '+%a %H:%M')
[[ $(says) == "  13 % can still be used until $at" ]] || fail "no speed known: $(says)"
echo "$((now - 1800)) 80" > "$cloud/.plan/.week-$A"; [[ $(says) == "  13 % can still be used until $at" ]] || fail "half an hour says nothing: $(says)"
echo "$((now - 30000)) 79" > "$cloud/.plan/.week-$A"   # 3 % in 6 hours: 5 % in the 10 that are left
[[ $(says) == "  13 % can still be used until $at, at the present speed about 5 % of it: start more" ]] || fail "the speed: $(says)"
echo "$((now - 7200)) 70" > "$cloud/.plan/.week-$A"; [[ $(says) == "  13 % can still be used until $at, at the present speed all of it" ]] || fail "fast enough: $(says)"
echo "$((now - 30000)) 82" > "$cloud/.plan/.week-$A"; [[ $(says) == *"about 0 % of it: start more" ]] || fail "at rest: $(says)"
plan 93 $until; [[ -z $(says) ]] || fail "2 % is not worth a word: $(says)"
plan 82 $((now + 200000)); [[ -z $(says) ]] || fail "its week does not end yet: $(says)"
plan 82 $((now - 5)); [[ -z $(says) ]] || fail "a week that is over: $(says)"
echo "ok: what can still be used"

# The same two figures for another program; it writes nothing.
state() { "$src/fcc-worker" cloud-state > "$tmp/out" || fail "cloud-state"; python3 -I -c 'import json, sys
a = json.load(open(sys.argv[1]))["accounts"][0]; print(a["canUse"], a["willUse"])' "$tmp/out"; }
fresh; echo "$A" > "$cloud/.accounts"; plan 82 $until; [[ $(state) == "13 None" ]] || fail "no speed: $(state)"
[[ ! -e $cloud/.plan/.week-$A ]] || fail "cloud-state changed something"
echo "$((now - 30000)) 79" > "$cloud/.plan/.week-$A"; [[ $(state) == "13 5" ]] || fail "both: $(state)"
plan 93 $until; [[ $(state) == "None None" ]] || fail "nothing to say: $(state)"
echo "ok: canUse and willUse"

# A swarm says it when more than twice as much can be used as will be.
note() {  # WEEK-BEFORE → what the swarm says of the plan
  fresh; plan 82 $until; echo "$((now - 30000)) $1" > "$cloud/.plan/.week-$A"
  printf 'cloud | look | %s | read | look\n' "$repo" > "$tmp/rows"
  CLAUDE_CONFIG_DIR=$one "$src/fcc-worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 || fail "the swarm: $(cat "$tmp/out")"
  rm -f "$cloud"/*/queued
  grep 'can still be used' "$tmp/out" || true
}
said=$(note 79); [[ $said == "note: 13% of the week's plan can still be used before it begins anew, at the present speed only about 5% of it: start more" ]] || fail "the note: $said $(cat "$tmp/out")"
said=$(note 77); [[ -z $said ]] || fail "8 of 13 is not less than half: $said"
echo "ok: the swarm says it"

# Each finished test leaves one line, and nothing of its command but a hash.
fresh; head=$(git rev-parse HEAD); sum=$(printf 'secret command' | sha256sum | cut -c1-64)
tree=$(git mktree < /dev/null)
done_test() {  # NUMBER EXIT [LINE]: a test of which the answer is there, seen twice
  local id; id=$(printf '0101-%06d-test-%04x' "$1" "$1"); mkdir -p "$cloud/$id"
  printf 'kind=test\nstore=%s/.git\nbase=%s\nhost=none\nsum=%s\ncmd=secret command\n' "$repo" "$head" "$sum" > "$cloud/$id/job"
  git update-ref "refs/fcc-cloud/$id" "$(git commit-tree "$tree" -m "FCC-CLOUD $id done" -m "exit=$2
seconds=7
head=$head
${3:-}")"
  lib "NOW=\$(date +%s); seen_result $id; seen_result $id"
}
done_test 1 1; done_test 2 0; done_test 3 0; done_test 4 1
done_test 5 137 oom=1   # it ran out of memory: not a finished test
[[ $(wc -l < "$cloud/.tested") == 4 && $(head -n 1 "$cloud/.tested") == "$now 7 1 $head $sum" ]] || fail "the lines: $(cat "$cloud/.tested")"
[[ $(stat -c %a "$cloud/.tested") == 600 ]] || fail "others may read it"
! grep -q secret "$cloud/.tested" || fail "the command is in it"
again() { "$src/fcc-worker" test --day | grep 'ran again' || true; }
# Four of one commit and command: three ran again, of which the last two after a pass.
[[ $(again) == "3 of 4 tests today ran again on the same commit, 2 of them after a pass" ]] || fail "today: $(again)"
"$src/fcc-worker" test --machines | grep -q '^3 of 4 tests today ran again' || fail "not beside the places"
clock 172800; [[ $(again) == "0 of 0 tests today ran again on the same commit, 0 of them after a pass" ]] || fail "another day: $(again)"
done_test 6 0; [[ $(again) == "1 of 1 "* ]] || fail "one of before counts: $(again)"
seq 1 5100 | awk '{ print 1, 2, 0, "c", "h" }' > "$cloud/.tested"; done_test 7 0
[[ $(wc -l < "$cloud/.tested") == 5000 && $(tail -n 1 "$cloud/.tested") == "$now 7 0 $head $sum" && $(stat -c %a "$cloud/.tested") == 600 ]] || fail "not 5000: $(wc -l < "$cloud/.tested")"
echo "ok: how often a test runs again"
