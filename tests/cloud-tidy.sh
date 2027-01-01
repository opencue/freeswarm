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

# publish: from the small store, but from the clone where git gives the clone alone a setting for the way there.
job=0101-000000-b-0000; mkdir "$cloud/$job"; : > "$cloud/$job/job"
# go URL → publish a commit of its own there; the pushes git is asked for are written down.
go() {
  : > "$tmp/pushes"
  git -C "$tmp/github.git" update-ref -d "refs/heads/fcc-cloud/$job"
  lib "test_commit() { git commit-tree -m test \"\$(git mktree < /dev/null)\"; }
    timeout() { [[ \" \$* \" != *' push '* ]] || echo \"\$*\" >> '$tmp/pushes'; command timeout \"\$@\"; }
    store='$repo/.git' url='$1'; publish $job" && git -C "$tmp/github.git" rev-parse -q --verify "refs/heads/fcc-cloud/$job" > /dev/null &&
    (( $(lines "$tmp/pushes") == 1 ))
}
small() { grep -q -- '--git-dir=.*/push.git push' "$tmp/pushes"; }
printf '[url "%s"]\n insteadOf = fake:hub\n' "$tmp/github.git" > "$tmp/only"

go "$tmp/github.git" && small || fail "a plain push is not the one of the small store"
git -C "$repo" config "url.$tmp/github.git.insteadOf" fake:hub
go fake:hub && small || fail "a setting of the clone's config is not in the small store"
git -C "$repo" config --remove-section "url.$tmp/github.git"

# The small store lies elsewhere, so `includeIf "gitdir:"` does not hold there.
cp "$tmp/gitconfig" "$tmp/gitconfig.plain"
printf '[includeIf "gitdir:%s/.git"]\n path = %s\n' "$repo" "$tmp/only" >> "$tmp/gitconfig"
go fake:hub || fail "a push that works from the clone failed (includeIf)"
! small && [[ ! -d $cloud/$job/push.git ]] || fail "includeIf: not from the clone, or the small store is left"
cp "$tmp/gitconfig.plain" "$tmp/gitconfig"

# The settings of a work tree are not in the clone's config either.
git -C "$repo" config extensions.worktreeConfig true
git -C "$repo" config --worktree "url.$tmp/github.git.insteadOf" fake:hub
go fake:hub && ! small || fail "a push that works from the clone failed (config.worktree)"
echo "cloud-tidy: ok"
