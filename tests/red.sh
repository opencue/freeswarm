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
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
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
# The start goes on in the background: wait until it is over, then count.
none() {
  for _ in $(seq 100); do ! compgen -G "$tmp/jobs/.red/start-*" > /dev/null || { sleep .2; continue; }; break; done
  [[ $(jobs) == "${1:-0}" ]] || fail "$(jobs) workers, not ${1:-0}: $(cat "$tmp/err" "$tmp/jobs/.red/failed.log" 2>/dev/null)"
}

printf '\033[31m FAIL \033[0m test/shop.test.ts > cart > adds one 12ms\nAssertionError: expected 1 to be 2\nTests  1 failed\n' > "$tmp/log"
red; [[ ! -s $tmp/err ]] || fail "red on main already: $(cat "$tmp/err")"
commit; red; said "1 test(s) red for the first time"; none
red; said "first time"; none
echo "ok: the first time, and the same commit again, start nothing"

commit; echo dirty >> file; red; said "no worker starts beside you"; none
git checkout -q file; old=$(git rev-parse HEAD); commit
"$worker" red 1 "$old" "$tmp/log" "pnpm test shop" 2> "$tmp/err"; said "no worker starts beside you"; none
echo "ok: nothing starts beside a window that goes on"

red; said "red again: test/shop.test.ts > cart > adds one"; none 1
id=$(basename "$(ls -d "$tmp"/jobs/.cloud/*-fix-*)"); [[ $id == *-fix-feat-shop-chat-* ]] || fail "name: $id"
said "a cloud worker called fix-feat-shop-chat repairs it now"
for _ in $(seq 50); do grep -q 'red at a second commit' "$tmp/briefs" && break; sleep .2; done
grep -q -- '--model sonnet --cloud' "$tmp/briefs" && grep -qF -- '- test/shop.test.ts > cart > adds one' "$tmp/briefs" &&
  grep -qF '> AssertionError: expected 1 to be 2' "$tmp/briefs" && grep -qF '  pnpm test shop' "$tmp/briefs" && grep -q 'Never skip, delete or loosen a test' "$tmp/briefs" || fail "brief: $(cat "$tmp/briefs")"
commit; red; said "$id (Feat/Shop_chat) has it already"; none 1
git checkout -qb other; commit; red; commit; red; said "has it already"; none 1
echo "ok: the second time one worker starts, on whatever branch"

rc=0 red; git checkout -q Feat/Shop_chat; commit; red; said "has it already"; none 1   # a pass elsewhere takes no worker away
rc=0 cmd="pnpm exec vitest run test/shop.test.ts" red; commit; red; said "first time"; none 1
rc=0 cmd="pnpm test" red; commit; red; said "first time"; none 1
rc=0 cmd="pnpm typecheck" red; commit; red; said "has it already"; none 1               # its worker is still at work
echo "ok: a run that passed starts the count again, a run of something else does not"

git checkout -qb twice; printf 'FAILED t.py::both\n' > "$tmp/both"
"$worker" red 1 HEAD "$tmp/both" pytest 2> /dev/null; commit
for i in 1 2 3 4; do "$worker" red 1 HEAD "$tmp/both" pytest 2> "$tmp/err.$i" & done; wait
none 2; [[ $(cat "$tmp"/err.[1-4] | grep -c 'repairs it now') == 1 ]] || fail "not one start: $(cat "$tmp"/err.[1-4])"
echo "ok: runs that end at the same moment start one worker"

git checkout -qb places; mkdir -p a b; printf 'FAILED t.py::same\n' > "$tmp/same"
(cd a && "$worker" red 1 HEAD "$tmp/same" pytest) 2> "$tmp/err"; said "first time"; commit
(cd b && "$worker" red 1 HEAD "$tmp/same" pytest) 2> "$tmp/err"; said "first time"; none 2
git checkout -qb side; commit; side=$(git rev-parse HEAD); git checkout -q places
"$worker" red 1 "$side" "$tmp/same" pytest 2> "$tmp/err"; [[ ! -s $tmp/err ]] || fail "a commit of another branch counts"
same() { "$worker" red "$1" HEAD "$tmp/same" "$2" 2> "$tmp/err"; }
same 1 pytest; said "first time"
same 0 "pytest other_t.py"; same 0 "pytest --ignore t.py"; same 0 "pytest t.py::other"; same 0 "pytest t.py -k other"
commit; same 1 pytest; said "red again: t.py::same"; none 3
# From the main folder pnpm says the package before each line; a pass in the folder of the package counts for it.
part() { printf '%s test: FAIL src/i.test.ts > works\n' "$1" > "$tmp/part"; "$worker" red 1 HEAD "$tmp/part" "pnpm -r test" 2> "$tmp/err"; }
part a; said "first time"; commit; part b; said "first time"; none 3
(cd a && "$worker" red 0 HEAD "$tmp/part" "vitest run src/i.test.ts"); commit; part a; said "first time"; none 3
part b; said "red again: src/i.test.ts > works (in b)"; none 4
echo "ok: packages, other branches, and passes of something else are kept apart"

git checkout -qb names
printf '%b\n' 'FAILED tests/test_a.py::test_one - assert 0' 'FAILED tests/test_a.py::test_p[a b] - x' 'FAILED tests/test_a.py::test_p[a c]' 'ERROR tests/test_a.py::fixture' \
  '--- FAIL: TestGo (0.01s)' 'FAIL\tpkg/b [build failed]' 'FAIL\tpkg/c\t0.1s' 'not ok 3 - counts' 'not ok 4 - later # TODO' '✖ node says no (1.5ms)' 'FAIL: a script' 'ERROR: test_x (mod.Case)' \
  ' FAIL  |web| src/a.test.tsx > b' ' FAIL  test/c.test.ts [ test/c.test.ts ]' 'a FAIL in a sentence' 'ok 5 - fine' \
  'FAIL src/d.test.js (5.2 s)' '  ● cart › adds' '  ● Console' '  ● Validation Warning:' 'FAIL web src/e.test.js' '  ● Test suite failed to run' \
  'FAILED tests/test_a.py::test_m[a - b] - x' 'FAILED tests/test_a.py::test_m[a - c] - x' 'packages/api test: FAILED tests/test_z.py::z - x' 'web:test: --- FAIL: TestTurbo' > "$tmp/log"
commit; red; said "18 test(s) red for the first time"
printf 'FAIL src/d.test.js\n  ● cart › removes\n' > "$tmp/log"; commit; red; said "1 test(s) red for the first time"; none 4
printf 'FAILED t.py::a\033]0;owned\a\033[31mb\001\n' > "$tmp/log"; commit; red; commit; red; said "red again: t.py::ab"
! LC_ALL=C grep -q $'[\001-\010\033]' "$tmp/err" || fail "control characters"; none 5
seq -f 'FAILED many.py::t%g' 30 > "$tmp/log"; commit; red; commit; red; said "and 19 more"; none 6; commit; red; said "and 9 more"; none 7
echo "nothing that names a test" > "$tmp/log"; commit; red; [[ ! -s $tmp/err ]] || fail "said: $(cat "$tmp/err")"
echo 'FAILED t.py::x' > "$tmp/log"
for rc in 75 96 124 137 143; do red; [[ ! -s $tmp/err ]] || fail "exit $rc counted"; done; rc=1
FCC_RED=0 red; [[ ! -s $tmp/err ]] || fail "FCC_RED=0"
"$worker" red off; red; [[ ! -s $tmp/err ]] || fail "off"; "$worker" red on; red; said "first time"
git checkout -q main; red; [[ ! -s $tmp/err ]] || fail "main counted"
! "$worker" red 1 HEAD "$tmp/none" x 2> /dev/null || fail "a log that is not there"
echo "ok: names of tests, no result, off and main"

# A worker that cannot start leaves the test free for the next try.
git checkout -q names; echo more >> file; git commit -qam "not on GitHub"; red; said "repairs it now"; none 7
grep -q "push first" "$tmp/jobs/.red/failed.log" || fail "why it did not start"
git push -q origin HEAD; red; said "repairs it now"; none 8
echo "ok: a start that failed is tried again"

# The window hears once that the worker is done.
printf '#!/usr/bin/env bash\ncat >> "$FAKE/mail"; echo >> "$FAKE/mail"; echo "$*" >> "$FAKE/mail-to"\n' > "$tmp/helper"
cp -r "$bin" "$tmp/bin"; cp "$tmp/helper" "$tmp/bin/fcc-cue"; export FCC_BIN_DIR="$tmp/bin"
"$tmp/bin/fcc-worker" _server_refresh; [[ ! -e $tmp/mail ]] || fail "mail before the end"
git clone -q "$tmp/hub.git" "$tmp/vm"; (cd "$tmp/vm" && git checkout -q "fcc-cloud/$id" 2>/dev/null || git -C "$tmp/vm" checkout -qb "fcc-cloud/$id" origin/Feat/Shop_chat
  cd "$tmp/vm" && git commit -q --allow-empty -m "FCC-CLOUD $id done" -m report && git push -q origin "HEAD:refs/heads/fcc-cloud/$id")
for _ in 1 2 3; do "$tmp/bin/fcc-worker" _server_refresh; sleep .5; done
[[ $(cat "$tmp/mail-to") == "send 11111111-window" ]] && grep -q "$id .*is over: done.*«test/shop.test.ts > cart > adds one»" "$tmp/mail" || fail "mail: $(cat "$tmp/mail" "$tmp/mail-to" 2>&1)"
echo "ok: the window hears it once"
