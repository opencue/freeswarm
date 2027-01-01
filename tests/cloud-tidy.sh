#!/usr/bin/env bash
# What fcc-cloud keeps for itself neither grows nor piles up, and a push from the small store of a test fails only where one from
# the clone would fail too. GitHub is a local repository: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
unset FCC_LOOP_ID FCC_CLOUD_HELPER FCC_CLOUD_ACCOUNT CLAUDE_CONFIG_DIR TMUX TMUX_PANE
export HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
cloud=$tmp/hand/.cloud repo=$tmp/repo
sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
# lib SHELL → run in the script itself, in the clone
lib() { (cd "$repo" && bash -c 'set -uo pipefail; . "$1"; eval "$2"' "$src/fcc-cloud" "$tmp/lib.sh" "$1"); }
lines() { wc -l < "$1"; }
parts() { find "$cloud" -regex '.*\.[0-9]+' -type f | wc -l; }

git init -q "$repo"
git -C "$repo" commit -q --allow-empty -m done -m 'USAGE output=5'
git init -q --bare "$tmp/github.git"
mkdir -p "$cloud/.mem" "$cloud/.plan"

# The times of jobs are cut to the last 2000 lines.
id=0101-000000-a-0000; mkdir "$cloud/$id"
printf 'store=%s\nmodel=sonnet\naccess=write\n' "$repo/.git" > "$cloud/$id/job"
git -C "$repo" update-ref "refs/fcc-cloud/$id" HEAD
echo "began=$(($(date +%s) - 600))" > "$cloud/$id/beat"
for _ in $(seq 6000); do echo 'x 1'; done > "$cloud/.times"
lib "took_time $id"
(( $(lines "$cloud/.times") == 2000 )) || fail ".times has $(lines "$cloud/.times") lines"
(( $(parts) == 0 )) || fail "took_time left a file behind"

# What a test took, likewise to 30.
key=0123456789abcdef01234567
seq 499 > "$cloud/.mem/$key"
lib "learn_mb 700 $key"
(( $(lines "$cloud/.mem/$key") == 30 )) || fail ".mem has $(lines "$cloud/.mem/$key") lines"
(( $(parts) == 0 )) || fail "learn_mb left a file behind"

# Left-overs older than a day go when a job's usage is counted; younger ones and everything else stay.
old=(.times.11 .whose.12 .usual.13 .max.14 .crew.15 .here.16 .machines.17 .day.18 ".mem/$key.19" .plan/.week-abc.20 "$id/.progress.21" "$id/.beat.22")
kept=(.times .usual ".mem/$key" .plan/.week-abc .usage-2027-01-01 "$id/answer.1" note.5)
for f in "${old[@]}" "${kept[@]}"; do : >> "$cloud/$f"; touch -d '2 days ago' "$cloud/$f"; done
: > "$cloud/.usual.99"
lib "count_usage $id HEAD"
for f in "${old[@]}"; do [[ ! -e $cloud/$f ]] || fail "$f is still there"; done
for f in "${kept[@]}" .usual.99; do [[ -e $cloud/$f ]] || fail "$f was removed"; done

# publish: from the small store, and from the clone only where that may help.
job=0101-000000-b-0000; mkdir "$cloud/$job"; : > "$cloud/$job/job"
# go URL → publish a commit of its own there; the git calls that push are written down.
go() {
  : > "$tmp/pushes"
  git -C "$tmp/github.git" update-ref -d "refs/heads/fcc-cloud/$job"
  lib "test_commit() { git commit-tree -m test \"\$(git mktree < /dev/null)\"; }
    timeout() { [[ \" \$* \" != *' push '* ]] || echo \"\$*\" >> '$tmp/pushes'; ${STUB:-} command timeout \"\$@\"; }
    store='$repo/.git' url='$1'; publish $job"
}
arrived() { git -C "$tmp/github.git" rev-parse -q --verify "refs/heads/fcc-cloud/$job" > /dev/null; }

go "$tmp/github.git" || fail "a plain push failed"
arrived && (( $(lines "$tmp/pushes") == 1 )) && grep -q -- '--git-dir=' "$tmp/pushes" || fail "a plain push is not the one of the small store"

# A setting that git gives the clone alone: the small store lies elsewhere, so `includeIf "gitdir:"` does not hold there.
printf '[url "%s"]\n insteadOf = fake:hub\n' "$tmp/github.git" > "$tmp/only"
printf '[includeIf "gitdir:%s/.git"]\n path = %s\n' "$repo" "$tmp/only" >> "$tmp/gitconfig"
go fake:hub || fail "a push that works from the clone failed"
arrived && (( $(lines "$tmp/pushes") == 2 )) || fail "no second try from the clone"
[[ ! -e $cloud/$job/push.log ]] || fail "push.log is left"

# A no to the push stays one, and so does a time limit that is over.
printf '#!/bin/sh\necho no >&2\nexit 1\n' > "$tmp/github.git/hooks/pre-receive"; chmod +x "$tmp/github.git/hooks/pre-receive"
! go "$tmp/github.git" 2> "$tmp/err" || fail "a rejected push passed"
(( $(lines "$tmp/pushes") == 1 )) || fail "a rejected push was tried again"
grep -q 'rejected' "$tmp/err" || fail "what git said is lost"
rm "$tmp/github.git/hooks/pre-receive"
STUB="[[ \" \$* \" != *' push '* ]] || return 124;"
! go "$tmp/github.git" || fail "a push over its time limit passed"
(( $(lines "$tmp/pushes") == 1 )) || fail "a push over its time limit was tried again"
unset STUB

# Both fail: what git said last is kept for the reason.
! go "$tmp/nowhere" 2> "$tmp/err" || fail "a push to nowhere passed"
(( $(lines "$tmp/pushes") == 2 )) && grep -q nowhere "$tmp/err" || fail "a push to nowhere: not both tried, or nothing said"
echo "cloud-tidy: ok"
