#!/usr/bin/env bash
# `fcc-ready`: every problem of a swarm file at once, before anything starts. Made-up rows in a temporary home: no network, no account.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(realpath "$(mktemp -d)")
trap 'rm -rf -- "$tmp"' EXIT
unset FCC_WORKER_DIR FCC_BIN_DIR FCC_CLOUD_SITES FCC_OPUS_REASON CLAUDE_CONFIG_DIR FCC_CLAUDE_PROFILES CODEX_HOME
export HOME=$tmp FCC_HOME=$tmp/.fcc FCC_LANG=en PYTHONDONTWRITEBYTECODE=1
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/bin/claude" FCC_CLOUD_ANY_REMOTE=1
mkdir -p "$tmp/bin" "$tmp/.fcc"
printf '#!/bin/sh\necho started >> "%s/started"\n' "$tmp" > "$tmp/bin/claude"; chmod +x "$tmp/bin/claude"
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
echo a.com > "$tmp/.fcc/cloud-sites.txt"
fail() { echo "FAIL: $*"; cat "$tmp/out" 2>/dev/null; exit 1; }
has() { grep -qF -- "$1" "$tmp/out" || fail "missing: $1"; }
hasnt() { ! grep -qF -- "$1" "$tmp/out" || fail "not expected: $1"; }
ready() { rc=0; python3 "$bin/fcc-ready" -f "$tmp/tasks" "$@" > "$tmp/out" 2>&1 || rc=$?; }

git init -q --bare "$tmp/hub.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
mkdir src; echo one > src/a; echo one > src/b; echo one > src/c; echo one > src/d; git add -A; git commit -qm first
git remote add origin "$tmp/hub.git"; git push -q origin main
trust() { printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"secret-account"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$1" > "$tmp/.claude.json"; }
trust "$repo"

# Wrong use is 2.
rc=0; python3 "$bin/fcc-ready" > "$tmp/out" 2>&1 || rc=$?; [ "$rc" = 2 ] || fail "no -f: $rc"
rc=0; python3 "$bin/fcc-ready" -f "$tmp/none" > "$tmp/out" 2>&1 || rc=$?; [ "$rc" = 2 ] || fail "no such file: $rc"
printf '# only a comment\n\n' > "$tmp/tasks"; ready; [ "$rc" = 2 ] || fail "no rows: $rc"

# A good file.
echo 'do it. SITES: a.com' > "$tmp/brief.md"
printf 'cloud:sonnet | one | %s | write | @%s\nfree | two | ~/repo | | look\n' "$repo" "$tmp/brief.md" > "$tmp/tasks"
ready; [ "$rc" = 0 ] || fail "good file: $rc"; has '2 rows, 0 to solve, 0 advice'

# All problems at once, each with its step.
printf 'cloud | gone | %s/nowhere | read | x\nfree | nobrief | %s | read | @%s/no.md\ncloud | site | %s | read | read it SITES: new.org, a.com\ncloud | plain | %s | read | x\nfree | | %s | read |\n' \
  "$tmp" "$repo" "$tmp" "$repo" "$tmp" "$repo" > "$tmp/tasks"
ready; [ "$rc" = 1 ] || fail "stops: $rc"
has 'line 1 (gone): no such folder'; has 'line 2 (nobrief): no such brief file'; has 'fcc-worker sites add new.org'
has 'line 4 (plain): the folder is no git repository'; has 'missing NAME'; has 'missing TASK'

touch "$tmp/empty.md"; printf 'free | e | %s | read | @%s/empty.md\n' "$repo" "$tmp" > "$tmp/tasks"; ready; [ "$rc" = 1 ] || fail "empty brief: $rc"; has 'the brief file is empty'

# Not trusted: told with the step, never approved, no account shown.
echo '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"secret-account"},"projects":{}}' > "$tmp/.claude.json"; cp "$tmp/.claude.json" "$tmp/claude.before"
printf 'cloud | one | %s | read | x\nclaude | here | %s | read | x\n' "$repo" "$repo" > "$tmp/tasks"
ready; [ "$rc" = 1 ] || fail "untrusted: $rc"; has 'Claude does not trust this repository yet'; has 'open claude once in ~/repo'; hasnt 'secret-account'; hasnt 'line 2'
cmp -s "$tmp/.claude.json" "$tmp/claude.before" && [ ! -e "$tmp/started" ] || fail "something was approved or started"
trust "$repo"

# Uncommitted and unpushed stop a cloud row only.
echo two > src/a
ready; [ "$rc" = 1 ] || fail "dirty: $rc"; has 'uncommitted changes'; has 'git -C ~/repo commit -a'; hasnt 'line 2'
git commit -qam second
ready; [ "$rc" = 1 ] || fail "unpushed: $rc"; has 'git -C ~/repo push -u origin HEAD'
git push -q origin main; ready; [ "$rc" = 0 ] || fail "pushed: $rc"
# No network without --net: an origin that cannot be reached changes nothing.
git remote set-url origin "$tmp/unreachable.git"
ready; [ "$rc" = 0 ] || fail "asked the network: $rc"
ready --net; [ "$rc" = 0 ] || fail "net: $rc"; has 'GitHub did not answer'
git remote set-url origin "$tmp/hub.git"; ready --net; [ "$rc" = 0 ] || fail "net, all there: $rc"; has '0 advice'

# Opus: advice, and the one refusal of swarm for a row that writes.
printf 'cloud:opus | r | %s | read | look\ncloud:opus | tidy | %s | read | MODEL: opus, because it is big. look\ncloud:opus | good | %s | write | MODEL: opus, because it is a database migration. do\n' "$repo" "$repo" "$repo" > "$tmp/tasks"
ready; [ "$rc" = 0 ] || fail "advice only: $rc"; has 'line 1 (r): Sonnet is probably enough'; has 'line 2 (tidy): Sonnet'; hasnt 'line 3'
printf 'cloud:opus | w | %s | write | do\n' "$repo" > "$tmp/tasks"
ready; [ "$rc" = 1 ] || fail "writer without a reason: $rc"; has 'swarm does not start'; has 'Sonnet is probably enough'
FCC_OPUS_REASON=0 ready; [ "$rc" = 0 ] || fail "reason switched off: $rc"

# JSON and Hungarian.
ready --json; [ "$rc" = 1 ] || fail "json: $rc"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["ok"] is False and d["rows"]==1 and {p["code"] for p in d["problems"]}=={"opus-no-reason","opus-model"}, d' "$tmp/out"
FCC_LANG=hu ready; has 'MEGÁLL  1. sor (w)'; has 'valószínűleg elég a Sonnet'

# Files that other worktrees changed and that are not merged.
wt() { git -C "$repo" worktree add -q -b "$1" "$tmp/wt/$1" main; }
wt dirty; echo x > "$tmp/wt/dirty/src/a"
wt ahead; (cd "$tmp/wt/ahead"; echo y > src/b; git commit -qam b)
wt squashed; (cd "$tmp/wt/squashed"; echo z > src/c; git commit -qam c); echo z > src/c; git commit -qam c-squashed; git push -q origin main
wt old; echo x > "$tmp/wt/old/src/d"
find "$tmp/wt/old" .git/worktrees/old -exec touch -d '3 days ago' {} +
printf 'free | w | %s | write | OWNS: src/\n' "$repo" > "$tmp/tasks"
index=$(stat -c %Y .git/worktrees/dirty/index)
sleep 1
ready; [ "$rc" = 0 ] || fail "overlap is advice: $rc"
has 'not merged: src/a'; has 'git -C ~/wt/dirty status'; has 'not merged: src/b'; hasnt 'wt/squashed'; hasnt 'wt/old'; hasnt 'not all were looked at'
[ "$(stat -c %Y .git/worktrees/dirty/index)" = "$index" ] || fail "the index of another worktree was written"
printf 'free | r | %s | read | OWNS: src/\n' "$repo" > "$tmp/tasks"; ready; has '0 advice'

# Many worktrees: at most 20 git calls, and it says that not all were looked at. Ten rows in under 2 seconds.
for i in $(seq 30); do wt "many$i"; done
mkdir "$tmp/count"; real=$(command -v git)
printf '#!/bin/sh\ncase "$*" in *--literal-pathspecs*) echo x >> "%s/calls";; esac\nexec %s "$@"\n' "$tmp" "$real" > "$tmp/count/git"; chmod +x "$tmp/count/git"
for i in $(seq 10); do printf 'cloud | w%s | %s | write | OWNS: src/\n' "$i" "$repo"; done > "$tmp/tasks"
start=$(date +%s%N); PATH="$tmp/count:$PATH" ready; ms=$(( ($(date +%s%N) - start) / 1000000 ))
[ "$rc" = 0 ] || fail "many: $rc"; has 'not all were looked at'
[ "$(wc -l < "$tmp/calls")" -le 20 ] || fail "$(wc -l < "$tmp/calls") git calls"
[ "$ms" -lt 2000 ] || fail "took ${ms} ms"
for i in $(seq 10); do printf 'cloud | d%s | %s/wt/many%s | write | OWNS: src/\n' "$i" "$tmp" "$i"; done > "$tmp/tasks"
start=$(date +%s%N); ready; apart=$(( ($(date +%s%N) - start) / 1000000 ))
[ "$rc" = 0 ] && [ "$apart" -lt 2000 ] || fail "ten folders: $rc, ${apart} ms"
echo "ok: fcc-ready (10 rows, 35 worktrees: ${ms} ms; 10 folders: ${apart} ms)"
