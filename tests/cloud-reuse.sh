#!/usr/bin/env bash
# What has just passed on a commit is not run again with the same command, and everything else is. Claude is a fake whose machine
# answers each test with the exit code this test wants, GitHub a local repository: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); tmp=$(realpath "$tmp")
trap 'touch "$tmp/end"; sleep .5; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_TEST_DOOR FCC_TEST_REUSE FCC_RED FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_WHOLE FCC_CLOUD_TESTS FCC_CLOUD_TESTS_DAY FCC_CLOUD_PLACE_WAIT
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_LANG=en FAKE=$tmp
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_SESSIONS=90 FCC_CLOUD_TEST_POLL=.2 FCC_CLOUD_TEST_WAIT=20
unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
# The machine: one loop for all sessions. `code` is what the command ends with, `ago` how long before now it began,
# `forged`: the result does not stand on the commit that says it has begun. Each command that ran leaves a line in `ran`.
cat > "$tmp/machine" <<'STUB'
#!/usr/bin/env bash
cd "$FAKE/hub.git"; done=" "
while [[ ! -e $FAKE/end ]]; do
  for ref in $(git for-each-ref --format='%(refname)' 'refs/heads/fcc-cloud/*-test-*'); do
    id=${ref##*/}; [[ $done != *" $id "* ]] || continue
    done+="$id "; job=$(git rev-parse "$ref")
    eval "$(git show "$job:run.sh" | sed -n '2p')"   # need lone id sha cmd secs every
    echo "$cmd" >> "$FAKE/ran"
    export GIT_AUTHOR_DATE="$(($(date +%s) - $(cat "$FAKE/ago"))) +0000"
    tree=$(printf '100644 blob %s\tlog\n' "$({ [[ ! -e $FAKE/refused ]] || echo "(the output could not be pushed)"; echo "output of $cmd"; } | git hash-object -w --stdin)" | git mktree)
    begun=$(git commit-tree "$tree" -p "$job" -m "FCC-CLOUD $id $([[ -e $FAKE/forged ]] && echo other || echo started)")
    code=$(cat "$FAKE/code"); state=failed; (( code )) || state=done
    git update-ref "$ref" "$(git commit-tree "$tree" -p "$begun" -m "FCC-CLOUD $id $state" -m "exit=$code
head=$sha
seconds=42
number=1
USAGE messages=1 output=1 input=1 cache_write=1 cache_read=1")" "$job"
  done
  sleep .1
done
STUB
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude" "$tmp/machine"
git init -q --bare "$tmp/hub.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
signed() {  # FOLDER UUID
  mkdir -p "$1"; printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"%s","organizationUuid":"o"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$2" "$repo" > "$1/.claude.json"
}
one=$tmp/.claude-accounts/one two=$tmp/.claude-accounts/two; signed "$one" private-a; signed "$two" private-b
export CLAUDE_CONFIG_DIR=$one
cloud=$tmp/hand/.cloud log=$tmp/hand/.cloud/.tested; : > "$tmp/ran"; echo 0 > "$tmp/code"; echo 42 > "$tmp/ago"
run() { rc=0; "$src/fcc-worker" test "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
ran() { wc -l < "$tmp/ran"; }
lines() { wc -l < "$log"; }
book() { cat "$cloud"/.tests-* | wc -l; }
"$tmp/machine" > "$tmp/machine.log" 2>&1 < /dev/null &
again() {  # WHY EXIT ARGS...: it ran
  local why=$1 want=$2 before; before=$(ran); shift 2; run "$@"
  [[ $rc == "$want" && $(ran) == $((before + 1)) ]] && ! grep -q reused "$tmp/err" || fail "$why: $rc, $(($(ran) - before)) runs, $(cat "$tmp/err" "$tmp/machine.log")"
}
kept() {  # WHY ARGS...: it did not run, and nothing was counted
  local why=$1 before; before="$(ran) $(lines) $(book)"; shift; run "$@"
  [[ $rc == 0 && "$(ran) $(lines) $(book)" == "$before" && $(cat "$tmp/out") == "output of ${*: -1}" && $(wc -l < "$tmp/err") == 1 ]] || fail "$why: $rc, $before, $(ran) $(lines) $(book), $(cat "$tmp/err")"
}
fresh() { rm -f "$log"; again "nothing is known" 0 "$@"; }

fresh 'make a'; [[ $(cat "$tmp/out") == "output of make a" ]] || fail "the output: $(cat "$tmp/out")"
head=$(git rev-parse HEAD)
kept "the same again" 'make a'
at=$(awk '{ print $7 }' "$log")
[[ $(cat "$tmp/err") == "[fcc-cloud] ${head:0:12} exit=0 (reused, not run again: it passed on this commit at $(date -d "@$at" '+%F %H:%M') and took 42 s; --again runs it)" ]] || fail "the line: $(cat "$tmp/err")"
kept "the commit by name" -s main 'make a'
FCC_CLOUD_TESTS_DAY=1 kept "no test is left today" 'make a'
again "--again" 0 --again 'make a'; again "--again behind an option" 0 -s main --again 'make a'
FCC_TEST_REUSE=0 again "switched off" 0 'make a'
kept "a pass of a forced run" 'make a'
echo "ok: a pass is reused, unless it is asked for"

rm -rf "$cloud/.outputs"; again "its output is gone" 0 'make a'; kept "its output is back" 'make a'
again "another command" 0 'make  a'
again "another time" 0 -t 60 'make a'
CLAUDE_CONFIG_DIR=$two again "another account" 0 'make a'
FCC_CLOUD_ACCOUNT=own again "only the own account" 0 'make a'
git init -q --bare "$tmp/hub2.git"; git push -q "$tmp/hub2.git" main
git remote set-url origin "$tmp/hub2.git"
FCC_CLOUD_TESTS_DAY=1 run 'make a'; [[ $rc == 75 ]] || fail "another repository: $rc $(cat "$tmp/err")"   # no machine answers there: that it asks for one is enough
git remote set-url origin "$tmp/hub.git"
git commit -q --allow-empty -m second; git push -q origin main
again "another commit" 0 'make a'; kept "that one again" 'make a'; kept "the first is still known" -s "$head" 'make a'
echo two > file; run 'make a'; [[ $rc == 96 ]] && grep -q 'commit first' "$tmp/err" || fail "uncommitted files: $rc $(cat "$tmp/err")"
git checkout -q file
before=$(ran); run --detach 'make a'; [[ $rc == 0 && $(ran) == $((before + 1)) ]] && grep -q '^detached ' "$tmp/out" || fail "detached: $rc $(cat "$tmp/out" "$tmp/err")"
rm -f "$log"; run --detach 'make a'; [[ $rc == 0 && $(lines) == 1 ]] || fail "a detached one leaves its line: $rc"
again "the pass of one that nobody waited for" 0 'make a'
echo "ok: command, time, account, repository and commit must be the same"

for code in 1 75 96; do
  fresh 'make b'; echo $code > "$tmp/code"
  again "red" $code --again 'make b'; again "exit $code is never reused, nor the pass before it" $code 'make b'
  echo 0 > "$tmp/code"
done
again "green again" 0 'make b'; kept "and reused" 'make b'
# Red with another time: the same commit and command have failed since.
echo 1 > "$tmp/code"; again "red with another time" 1 -t 60 'make b'; echo 0 > "$tmp/code"; again "a red run takes it back" 0 'make b'
# An answer that the caller does not believe is exit 0 in its text only.
rm -f "$log"; touch "$tmp/forged"; again "a wrong answer" 96 'make c'; rm "$tmp/forged"; [[ $(lines) == 1 ]] || fail "no line of it"
again "no result" 0 'make c'
touch "$tmp/refused"; fresh 'make e'; again "its output was refused" 0 'make e'; rm "$tmp/refused"
echo "ok: only a pass"

fresh 'make d'; sed -i -E "s/[0-9]+\$/$(($(date +%s) - 21500))/" "$log"; kept "nearly six hours" 'make d'
sed -i -E "s/[0-9]+\$/$(($(date +%s) - 21601))/" "$log"; again "more than six hours" 0 'make d'
fresh 'make d'; sed -i -E "s/[0-9]+\$/$(($(date +%s) + 900))/" "$log"; again "a time to come" 0 'make d'
# It ended long ago, and its caller has slept since: the end counts, not when it was seen.
echo 30000 > "$tmp/ago"; fresh 'make d'; again "seen late" 0 'make d'
echo -900 > "$tmp/ago"; fresh 'make d'; kept "the clock of the machine is fast" 'make d'; echo 42 > "$tmp/ago"
# A line of before has no key.
fresh 'make d'; sed -i -E 's/^(([^ ]+ ){4}[^ ]+) .*/\1/' "$log"; again "an old line" 0 'make d'
! grep -q 'private\|make' "$log" || fail "the line says too much: $(cat "$log")"
"$src/fcc-worker" test --day | grep -qx '1 of 2 tests today ran again on the same commit, 1 of them after a pass' || fail "the count: $("$src/fcc-worker" test --day)"
echo "ok: six hours, from its end"

# A pass that is reused is one for the red tests of this branch too.
git checkout -qb work; git commit -q --allow-empty -m third; git push -q origin work
FCC_RED=0 again "a pass the book has not seen" 0 'pytest'
echo 'FAILED t.py::one' > "$tmp/red"; "$src/fcc-worker" red 1 HEAD "$tmp/red" pytest > /dev/null 2>&1 || true
grep -rqs 't.py' "$tmp/hand" --include='*.json' || fail "no red test in the book"
run 'pytest'; grep -q reused "$tmp/err" || fail "not reused: $(cat "$tmp/err")"
! grep -rqs 't.py' "$tmp/hand" --include='*.json' || fail "still red in the book"
echo "ok: the book of red tests"

# What asks the network must ask it each time.
before=$(ran); "$src/fcc-sites" probe docs.python.org > /dev/null 2>&1; "$src/fcc-sites" probe docs.python.org > /dev/null 2>&1
[[ $(ran) == $((before + 2)) ]] || fail "sites probe was reused"
echo "ok: a probe always runs"
