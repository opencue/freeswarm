#!/usr/bin/env bash
# fcc-worker red: a test that is red again at a later commit gets one cloud worker, and only then.
# Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin") worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_RED FCC_RED_KIND
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=11111111-window FCC_SERVER_POLL=0
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
git init -q --bare "$tmp/hub.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main; git checkout -qb Feat/Shop_chat
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE/briefs"
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"; touch "$tmp/briefs"
commit() { echo "$RANDOM$RANDOM" >> file; git commit -qam "${1:-try}"; git push -q origin HEAD; }
red() { "$worker" red "${rc:-1}" HEAD "$tmp/log" "${cmd:-pnpm test shop}" > "$tmp/out" 2> "$tmp/err" || fail "exit $?: $(cat "$tmp/err")"; [[ ! -s $tmp/out ]] || fail "output"; }
said() { grep -qF -- "$1" "$tmp/err" || fail "not said: $1: $(cat "$tmp/err")"; }
jobs() { find "$tmp/jobs/.cloud" -mindepth 1 -maxdepth 1 -name '*-fix-*' 2>/dev/null | wc -l; }
none() { [[ $(jobs) == "${1:-0}" ]] || fail "$(jobs) workers: $(cat "$tmp/err")"; }

printf '\033[31m FAIL \033[0m test/shop.test.ts > cart > adds one 12ms\nAssertionError: expected 1 to be 2\nTests  1 failed\n' > "$tmp/log"
red; said "1 test(s) red for the first time"; none
red; said "first time"; none
echo "ok: the first time, and the same commit again, start nothing"

commit; echo dirty >> file; red; said "no worker starts beside you"; none
git checkout -q file; old=$(git rev-parse HEAD); commit
"$worker" red 1 "$old" "$tmp/log" "pnpm test shop" 2> "$tmp/err"; said "no worker starts beside you"; none
echo "ok: nothing starts beside a window that goes on"

red; said "red again: test/shop.test.ts > cart > adds one"; none 1
id=$(basename "$(ls -d "$tmp"/jobs/.cloud/*-fix-*)"); [[ $id == *-fix-feat-shop-chat-* ]] || fail "name: $id"
said "fcc-worker result $id"
for _ in $(seq 50); do grep -q 'red at a second commit' "$tmp/briefs" && break; sleep .2; done
grep -q -- '--model sonnet --cloud' "$tmp/briefs" && grep -qF -- '- test/shop.test.ts > cart > adds one' "$tmp/briefs" &&
  grep -qF 'expected 1 to be 2' "$tmp/briefs" && grep -qF '  pnpm test shop' "$tmp/briefs" && grep -q 'Never skip, delete or loosen a test' "$tmp/briefs" || fail "brief: $(cat "$tmp/briefs")"
commit; red; said "$id (Feat/Shop_chat) has it already"; none 1
git checkout -qb other; commit; red; commit; red; said "has it already"; none 1; git checkout -q Feat/Shop_chat
echo "ok: the second time one worker starts, on whatever branch"

rc=0 cmd="pnpm exec vitest run test/shop.test.ts" red; commit; red; said "first time"; none 1
rc=0 red; commit; red; said "first time"; none 1
echo "ok: a run that passed starts the count again"

git checkout -qb names
printf '%s\n' 'FAILED tests/test_a.py::test_one - assert 0' '--- FAIL: TestGo (0.01s)' 'not ok 3 - counts' 'not ok 4 - later # TODO' '✖ node says no (1.5ms)' 'FAIL: a script' \
  ' FAIL  |web| src/a.test.tsx > b' ' FAIL  test/c.test.ts [ test/c.test.ts ]' 'FAIL src/d.test.js (5.2 s)' 'a FAIL in a sentence' 'ok 5 - fine' > "$tmp/log"
red; said "8 test(s) red for the first time"
echo "nothing that names a test" > "$tmp/log"; commit; red; [[ ! -s $tmp/err ]] || fail "said: $(cat "$tmp/err")"
echo 'FAILED t.py::x' > "$tmp/log"
for rc in 75 96 124 137 143; do red; [[ ! -s $tmp/err ]] || fail "exit $rc counted"; done; rc=1
FCC_RED=0 red; [[ ! -s $tmp/err ]] || fail "FCC_RED=0"
"$worker" red off; red; [[ ! -s $tmp/err ]] || fail "off"; "$worker" red on; red; said "first time"
git checkout -q main; red; [[ ! -s $tmp/err ]] || fail "main counted"
! "$worker" red 1 HEAD "$tmp/none" x 2> /dev/null || fail "a log that is not there"
echo "ok: names of tests, no result, off and main"

# A worker that cannot start leaves the test free for the next try.
git checkout -q names; echo more >> file; git commit -qam "not on GitHub"; red; said "no worker started: "; none 1
git push -q origin HEAD; red; none 2
echo "ok: a start that failed is tried again"

# The window hears once that the worker is done.
printf '#!/usr/bin/env bash\ncat >> "$FAKE/mail"; echo >> "$FAKE/mail"; echo "$*" >> "$FAKE/mail-to"\n' > "$tmp/helper"
cp -r "$bin" "$tmp/bin"; cp "$tmp/helper" "$tmp/bin/fcc-cue"
"$tmp/bin/fcc-worker" _server_refresh; [[ ! -e $tmp/mail ]] || fail "mail before the end"
git clone -q "$tmp/hub.git" "$tmp/vm"; (cd "$tmp/vm" && git checkout -q "fcc-cloud/$id" 2>/dev/null || git -C "$tmp/vm" checkout -qb "fcc-cloud/$id" origin/Feat/Shop_chat
  cd "$tmp/vm" && git commit -q --allow-empty -m "FCC-CLOUD $id done" -m report && git push -q origin "HEAD:refs/heads/fcc-cloud/$id")
for _ in 1 2 3; do "$tmp/bin/fcc-worker" _server_refresh; sleep .5; done
[[ $(cat "$tmp/mail-to") == "send 11111111-window" ]] && grep -q "$id .*test/shop.test.ts > cart > adds one .*done" "$tmp/mail" || fail "mail: $(cat "$tmp/mail" "$tmp/mail-to" 2>&1)"
echo "ok: the window hears it once"
