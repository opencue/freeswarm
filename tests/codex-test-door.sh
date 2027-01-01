#!/usr/bin/env bash
# Exercise the real attempt monitor without accounts, network or model calls.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp PATH="$tmp:$(getconf PATH)" FCC_BIN_DIR=$tmp FCC_HOME=$tmp/.fcc
export FCC_WORKER_DIR=$FCC_HOME/workers FCC_CODEX_BIN=$tmp/codex FCC_CODEX_STALL=3
export FCC_CLOUD_ANY_REMOTE=1 FCC_REQUIRE_WRITES=0 GIT_CONFIG_GLOBAL=/dev/null
unset FCC_TEST_DOOR FCC_URL FCC_FAST_START FCC_BACKOFF_MAX GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE
ln -s "$worker" "$tmp/fcc-worker"
ln -s "${worker%/*}/fcc-testdoor" "$tmp/fcc-testdoor"
fail() { echo "FAIL: $*" >&2; exit 1; }

# Load the worker functions without launching the scheduler.
source <(sed '/^case "${1:-}" in$/,$d' "$worker")

git init -q --bare "$tmp/origin"
git init -q "$tmp/main"
cd "$tmp/main"
git remote add origin "$tmp/origin"
echo original > tracked
echo "csk-$(printf 'b%.0s' {1..40})" > cleaned
echo 'locked filter=probe' > .gitattributes
echo cipher > locked
echo public > .env
echo ignored > .gitignore
git add .
git update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,mod
git -c user.name=test -c user.email=t@t commit -qm base
git push -q origin HEAD:refs/heads/main
pushed=$(git rev-parse HEAD)
git worktree add -q --detach "$tmp/work tree" HEAD
cd "$tmp/work tree"
echo private > unpushed-secret
git add unpushed-secret
git -c user.name=test -c user.email=t@t commit -qm 'not on GitHub'
git rm -q unpushed-secret
git update-index --cacheinfo 160000,2222222222222222222222222222222222222222,mod
git -c user.name=test -c user.email=t@t commit -qm 'still not on GitHub'
echo "$pushed" > "$tmp/pushed"
git rm -q --cached .env
echo .env >> .gitignore
echo password > .env
echo forced > ignored-but-tracked
echo ignored-but-tracked > .git-ignore-extra
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.excludesFile GIT_CONFIG_VALUE_0="$PWD/.git-ignore-extra"
echo by-environment >> .git-ignore-extra
echo private > by-environment
git add -f ignored-but-tracked
echo staged > tracked
git add tracked
echo changed > tracked
echo 'no key any more' > cleaned
echo new > 'new file'
echo private > ignored
git config filter.probe.clean 'echo "$PWD: $(ps -o args= $PPID)" >> "$HOME/filter"; cat'
# A submodule's own config is the worker's to write: its filter must not run outside the sandbox.
git init -q mod
echo a > mod/a
git -C mod add a
git -C mod -c user.name=test -c user.email=t@t commit -qm mod
echo '* filter=probe' > mod/.gitattributes
git -C mod config filter.probe.clean 'echo "$PWD: $(ps -o args= $PPID)" >> "$HOME/filter"; cat'
echo b > mod/a
head=$(git rev-parse HEAD)
index=$(git rev-parse --git-path index)
cp "$index" "$tmp/index"

cat > "$tmp/fcc-cloud" <<'CLOUD'
set -eu
[[ $1 == test && $2 == --again ]] || exit 91; shift 2; set -- test "$@"   # each test of the door runs
[[ $FCC_RED == 0 && $1 == test && $2 == -s && $4 == -t && $5 == 15 && $# == 6 ]] || exit 91
git ls-remote origin 'refs/heads/fcc-cloud/door-*' | grep -q "^$3" || exit 92
[[ $(git show "$3:tracked") == changed && $(git show "$3:new file") == new ]] || exit 93
[[ $(git rev-parse "$3:mod") == 2222222222222222222222222222222222222222 ]] || exit 95
[[ $(git rev-parse "$3^") == "$(cat "$HOME/pushed")" && $(git log -1 --format=%s "$3") == *"[skip ci]" ]] || exit 97
! git cat-file -e "$3:.env" 2>/dev/null || exit 99
[[ $(git show "$3:ignored-but-tracked") == forced ]] || exit 98
if git cat-file -e "$3:by-environment" 2>/dev/null; then exit 90; fi
if git cat-file -e "$3:ignored" 2>/dev/null; then exit 94; fi
echo "$6" >> "$HOME/calls"
case "$6" in
  wait) sleep 6 ;;
  hang) trap 'touch "$HOME/hang-ended"; exit 143' TERM; for _ in {1..300}; do sleep .1; done ;;
  stop) trap 'touch "$HOME/cancelled"; exit 143' TERM
        touch "$HOME/running"; sleep 60 ;;
  'literal; touch LOCAL') printf 'a\0\377b' ;;
  *) echo note >&2; exit "$6" ;;
esac
CLOUD

cat > "$tmp/codex" <<'CODEX'
#!/usr/bin/env bash
set -euo pipefail
prompt=$(cat)
check() {
  local expected=$1 rc=0
  shift
  fcc-worker test -d "$PWD" -t 15 "$@" || rc=$?
  [[ $rc == "$expected" ]] || { echo "expected $expected, got $rc for $*" >&2; exit 1; }
}
case $(cat "$HOME/mode") in
  none) [[ -z ${FCC_TEST_DOOR+x} && $prompt != *'fcc-worker test'* ]] ;;
  stop) check 0 stop ;;
  hang)
    ln -s "csk-$(printf 'c%.0s' {1..40})" pointer
    check 96 0 2>&1 | grep -F pointer > /dev/null
    rm pointer
    # A caller that is gone ends its test, and the next one gets its turn.
    timeout -s KILL 2 fcc-worker test -t 15 hang || :
    for _ in {1..150}; do [[ ! -e $HOME/hang-ended ]] || break; sleep .1; done
    [[ -e $HOME/hang-ended ]] || { echo "an abandoned test goes on" >&2; exit 1; }
    check 0 0 ;;
  part) check 0 0 ;;
  refused) check 96 0 ;;
  token) check 96 0 2> "$HOME/said"; grep -q 'origin holds a name or token' "$HOME/said"
         if grep -q sometoken "$HOME/said"; then exit 1; fi ;;
  write)
    [[ $prompt == *'fcc-worker test "COMMAND"'* && $* == *"--add-dir $FCC_TEST_DOOR"* ]]
    [[ $(stat -c %a "$FCC_TEST_DOOR") == 700 ]]
    check 0 --again wait
    for code in 0 1 75 96; do check "$code" "$code"; done
    check 0 'literal; touch LOCAL' > "$HOME/output"
    cmp "$HOME/output" <(printf 'a\0\377b')
    [[ -z $(check 0 0 2>/dev/null) && $(check 0 0 2>&1) == note ]]
    check 0 0 & first=$!
    check 1 1 & second=$!
    wait "$first"; wait "$second"
    for secret in .env.local production.env id_ed25519 .credentials.json .npmrc .netrc; do
      echo "key of $secret" > "$secret"
      check 96 0 2>&1 | grep -F "$secret" > /dev/null   # stdout is for events
      ! git cat-file -e "$(git hash-object "$secret")" 2>/dev/null || { echo "$secret is in the repository" >&2; exit 1; }
      rm "$secret"
    done
    printf -- 'a\0b\n-----BEGIN RSA PRIVATE KEY-----\n' > notes.md   # binary for git
    check 96 0 2>&1 | grep -F notes.md > /dev/null
    for key in nvapi- sk-or-v1- csk-; do
      echo "$key$(printf 'a%.0s' {1..40})" > notes.md
      check 96 0 2>&1 | grep -F notes.md > /dev/null
    done
    rm notes.md
    for flag in -s --day --detach; do check 96 "$flag"; done
    check 96 -d / 0
    rc=0; (cd / && fcc-worker test 0) || rc=$?
    [[ $rc == 96 ]]
    ;;
esac
echo '{"type":"item.completed","item":{"type":"command_execution"}}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"ok"}}'
echo '{"type":"turn.completed"}'
CODEX
chmod +x "$tmp/codex"
ln -s codex "$tmp/fcc-codex"

accounts() { echo "$HOME"; }
grep -qw fcc-testdoor "${worker%/*}/../scripts/commands.sh" || fail 'not installed'
trusted_prompt=fixture handoff_note="" kind=run
attempt() {
  local job="$ROOT/$1" lane=$2 allow=$3 account=codex:fake
  [[ $lane != fcc ]] || account=""
  mkdir -p "$job"
  printf 'kind=%s\naccount=%s\nengine=codex\nname=test\n' "$kind" "$account" > "$job/meta"
  echo "$4" > "$tmp/mode"
  set +e
  run_attempt "$job" "$lane" 40 "" "$allow" "${add:-}"
  set -e
  if [[ ${ATTEMPT_REASON:-ok} != "${5:-ok}" ]]; then
    cat "$job/stderr.log" "$job/attempts.log" >&2
    fail "$1: $ATTEMPT_REASON"
  fi
  [[ -z $(git --git-dir="$tmp/origin" for-each-ref refs/heads/fcc-cloud/door-\*) ]] || fail "branch left behind"
}
GIT_DIR=$tmp/main/.git attempt write claude Write write   # a caller's repository is not the worker's
[[ $(wc -l < "$tmp/calls") == 10 && ! -e LOCAL && ! -e $tmp/filter ]] || fail "unsafe command or filter: $(wc -l < "$tmp/calls") calls, $(cat "$tmp/filter" 2>/dev/null)"
[[ $(git rev-parse HEAD) == "$head" && $(<tracked) == changed && $(<"new file") == new && $(<ignored) == private ]] || fail "worktree changed"
cmp "$index" "$tmp/index"
echo "ok: snapshot, exit codes, binary output, concurrent calls, secrets and stall credit"
attempt hang claude Write hang
echo "ok: a test ends with its caller"
attempt free fcc Write none
attempt read claude Read none
add=$tmp attempt added claude Write none
kind=planned attempt planned claude Write none
echo "ok: free, read-only and planned attempts have no door"
( for _ in {1..100}; do
    if [[ -e $tmp/running ]]; then touch "$ROOT/stop/ctl.stop"; exit 0; fi
    sleep .1
  done
  exit 1
) & stopper=$!
attempt stop claude Write stop stopped
wait "$stopper"
[[ -e $tmp/cancelled ]] || fail "cloud not cancelled"
echo "ok: stop cancels the test and deletes the branch"

# A worker in a subfolder: what others change beside it stays here.
git add -A -- ':!mod'
git -c user.name=test -c user.email=t@t commit -qm 'beside it, not on GitHub'
echo 'tracked filter=probe' > .gitattributes
rm -f "$tmp/filter"   # git itself has just run it here
attempt filter claude Write refused
[[ ! -e $tmp/filter ]] || fail "a filter ran: $(cat "$tmp/filter")"
git checkout -q "$pushed" -- .gitattributes
: > .gitattributes
echo plain > locked
attempt unlocked claude Write refused
git checkout -q "$pushed" -- .gitattributes
echo cipher > locked
mkdir part
echo mine > part/mine
cat > "$tmp/fcc-cloud" <<'CLOUD'
[[ $2 == --again ]] || exit 91; shift
[[ $6 == 'cd -- part/ || exit 96; 0' ]] && git cat-file -e "$3:part/mine" && ! git cat-file -e "$3:new file" 2>/dev/null
CLOUD
cd part
attempt part claude Write part
echo "ok: a snapshot holds only the worker's folder"
cd ..
calls=$(git --git-dir="$tmp/origin" rev-parse refs/heads/main)
# Somebody else has pushed since: the parent is an ancestor of what the remote has now.
git clone -q "$tmp/origin" "$tmp/colleague" -b main
git -C "$tmp/colleague" -c user.name=c -c user.email=c@c commit -q --allow-empty -m later
git -C "$tmp/colleague" push -q origin main
# The remote refuses to delete: the result still counts, and the next worker's helper takes the branch away.
doors() { git --git-dir="$tmp/origin" for-each-ref refs/heads/fcc-cloud/door-\*; }
cat > "$tmp/fcc-cloud" <<< 'exit 0'
git --git-dir="$tmp/origin" config receive.denyDeletes true
left=$( (attempt left claude Write part) 2>&1 ) && fail "the branch should be left"
[[ $left == *'branch left behind'* && -n $(doors) ]] || fail "leftover: $left"
git --git-dir="$tmp/origin" config receive.denyDeletes false
git init -q --bare "$tmp/moved"
git remote set-url origin "$tmp/moved"   # the branch is deleted where it was pushed to
git push -q origin "$pushed:refs/heads/main"
sed -i "1s|.*|$tmp/no such clone|" "$ROOT"/.testdoor/*   # the clone it came from is gone
grep -q 'a snapshot stays on GitHub' "$ROOT/left/stderr.log" || fail "nobody was told"
attempt swept claude Write part
git remote set-url origin "$tmp/origin"
[[ -z $(doors) && -z $(ls "$ROOT/.testdoor") ]] || fail "leftover not swept"
echo "ok: a branch that could not be deleted is deleted later"
# A worker that can write the program which starts its tests gets none.
mkdir helpers
cp "$tmp/fcc-cloud" helpers/
ln -sf "$PWD/helpers/fcc-cloud" "$tmp/fcc-cloud"
attempt helper claude Write refused
rm -r helpers "$tmp/fcc-cloud"
echo 'exit 0' > "$tmp/fcc-cloud"
# A tracked .env with a real password in it.
git add -f .env
attempt env claude Write refused
git rm -q --cached .env
calls=$(git --git-dir="$tmp/origin" rev-parse refs/heads/main)
# A remote-tracking ref of a branch that is gone proves nothing.
git update-ref refs/remotes/origin/gone HEAD
cat > "$tmp/fcc-cloud" <<'CLOUD'
shift
[[ $(git rev-parse "$3^") == "$(cat "$HOME/pushed")" ]]
CLOUD
attempt gone claude Write part
git remote set-url origin "https://sometoken@github.com.invalid/a/b"
attempt token claude Write token
git remote set-url origin "$tmp/origin"
git init -q --bare "$tmp/other"
git remote set-url --push origin "$tmp/other"
attempt pushurl claude Write refused
[[ -z $(git --git-dir="$tmp/other" for-each-ref) && $(git --git-dir="$tmp/origin" rev-parse refs/heads/main) == "$calls" ]] || fail "pushed elsewhere"
echo "ok: the parent is asked from the remote, another push repository is refused"
