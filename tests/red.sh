#!/usr/bin/env bash
# fcc-worker red: a test that is red again at a later commit gets one cloud worker, and only then.
# Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d) worker=$tmp/bin/fcc-worker
trap 'rm -rf -- "$tmp" 2> /dev/null || { sleep 1; rm -rf -- "$tmp"; }' EXIT   # a start in the background may still write
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_RED FCC_RED_KIND
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$tmp/bin" FCC_SESSION_ID=11111111-window FCC_SERVER_POLL=0
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset TMUX TMUX_PANE FCC_CLOUD_OWN FCC_CLOUD_MODEL FCC_CLOUD_MAX CODEX_THREAD_ID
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
# The programs are a copy: in it `fcc-worker test` is a fake that says what the files main.rc and main.out hold, and waits while there is a file hold.
cp -r "$bin" "$tmp/bin"; mv "$tmp/bin/fcc-worker" "$tmp/bin/fcc-worker.real"
cat > "$tmp/bin/fcc-worker" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == swarm && -e $FAKE/slow ]]; then touch "$FAKE/swarming"; while [[ -e $FAKE/slow ]]; do sleep .1; done; fi
[[ $1 == test ]] || exec bash "$FAKE/bin/fcc-worker.real" "$@"
printf '%s|' "$FCC_RED" "${FCC_CLOUD_OWN:-}" "$PWD" "$@" >> "$FAKE/asked"; echo >> "$FAKE/asked"
while [[ -e $FAKE/hold ]]; do sleep .1; done
cat "$FAKE/main.out"; exit "$(cat "$FAKE/main.rc")"
STUB
main() { echo "$1" > "$tmp/main.rc"; printf '%b' "${2:-}" > "$tmp/main.out"; }
main 0 "all passed\n"
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
chmod +x "$tmp/claude" "$worker"; touch "$tmp/briefs" "$tmp/asked"
commit() { echo "$RANDOM$RANDOM" >> file; git commit -qam "${1:-try}"; git push -q origin HEAD; }
red() { "$worker" red "${rc:-1}" HEAD "$tmp/log" "${cmd:-pnpm test shop}" > "$tmp/out" 2> "$tmp/err" || fail "exit $?: $(cat "$tmp/err")"; [[ ! -s $tmp/out ]] || fail "output"; }
stopped() { for _ in $(seq 100); do [[ $(cat "$tmp/jobs/.cloud/$1/state" 2>/dev/null) != stopped ]] || return 0; sleep .1; done; fail "$1 still waits"; }
said() { grep -qF -- "$1" "$tmp/err" || fail "not said: $1: $(cat "$tmp/err")"; }
jobs() { find "$tmp/jobs/.cloud" -mindepth 1 -maxdepth 1 -name '*-fix-*' 2>/dev/null | wc -l; }
# The start goes on in the background: wait until it is over, then count.
none() {
  for _ in $(seq 100); do ! compgen -G "$tmp/jobs/.red/start-*" > /dev/null || { sleep .2; continue; }; break; done
  [[ $(jobs) == "${1:-0}" ]] || fail "$(jobs) workers, not ${1:-0}: $(cat "$tmp/err" "$tmp/jobs/.red/failed.log" 2>/dev/null)"
}

printf '\033[31m FAIL \033[0m test/shop.test.ts > cart > adds one\nAssertionError: expected 1 to be 2\nTests  1 failed\n' > "$tmp/log"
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
said "a cloud worker called fix-feat-shop-chat starts, unless something changes in this folder"; said "to see whether the default branch is red too"
said "your first change keeps the worker away"; ! grep -v '^\[fcc-red\] ' "$tmp/err" || fail "a line without its prefix"
for _ in $(seq 50); do grep -q 'red at a second commit' "$tmp/briefs" && break; sleep .2; done
grep -q -- '--model sonnet --cloud' "$tmp/briefs" && grep -qF -- '- test/shop.test.ts > cart > adds one' "$tmp/briefs" &&
  grep -qF '> AssertionError: expected 1 to be 2' "$tmp/briefs" && grep -qF '  pnpm test shop' "$tmp/briefs" && grep -q 'Never skip, delete or loosen a test' "$tmp/briefs" || fail "brief: $(cat "$tmp/briefs")"
commit; red; said "$id has it already"; none 1
git checkout -qb other; commit; red; commit; red; said "a cloud worker called fix-other"; none 2   # it may have broken it in its own way
echo "ok: the second time one worker starts, for each branch"

rc=0 red; git checkout -q Feat/Shop_chat; commit; red; said "$id has it already"; none 2   # a pass elsewhere takes no worker away
rc=0 cmd="pnpm exec vitest run test/shop.test.ts" red; commit; red; said "first time"; none 2
rc=0 cmd="pnpm test" red; commit; red; said "first time"; none 2
rc=0 cmd="pnpm typecheck" red; commit; red; said "has it already"; none 2               # its worker is still at work
echo "ok: a run that passed starts the count again, a run of something else does not"

git checkout -qb twice; printf 'FAILED t.py::both\n' > "$tmp/both"
"$worker" red 1 HEAD "$tmp/both" pytest 2> /dev/null; commit
for i in 1 2 3 4; do "$worker" red 1 HEAD "$tmp/both" pytest 2> "$tmp/err.$i" & done; wait
none 3; [[ $(cat "$tmp"/err.[1-4] | grep -c 'a cloud worker called') == 1 ]] || fail "not one start: $(cat "$tmp"/err.[1-4])"
echo "ok: runs that end at the same moment start one worker"

git checkout -qb places; mkdir -p a b; printf 'FAILED t.py::same\n' > "$tmp/same"
(cd a && "$worker" red 1 HEAD "$tmp/same" pytest) 2> "$tmp/err"; said "first time"; commit
(cd b && "$worker" red 1 HEAD "$tmp/same" pytest) 2> "$tmp/err"; said "first time"; none 3
git checkout -qb side; commit; side=$(git rev-parse HEAD); git checkout -q places
"$worker" red 1 "$side" "$tmp/same" pytest 2> "$tmp/err"; [[ ! -s $tmp/err ]] || fail "a commit of another branch counts"
same() { "$worker" red "$1" HEAD "$tmp/same" "$2" 2> "$tmp/err"; }
same 1 pytest; said "first time"
same 0 "pytest other_t.py"; same 0 "pytest --ignore t.py"; same 0 "pytest t.py::other"; same 0 "pytest t.py -k other"
commit; same 1 pytest; said "red again: t.py::same"; none 4
# From the main folder pnpm says the package before each line; a pass in the folder of the package counts for it.
part() { printf '%s test: FAIL src/i.test.ts > works\n' "$1" > "$tmp/part"; "$worker" red 1 HEAD "$tmp/part" "pnpm -r test" 2> "$tmp/err"; }
part a; said "first time"; commit; part b; said "first time"; none 4
(cd a && "$worker" red 0 HEAD "$tmp/part" "vitest run src/i.test.ts"); commit; part a; said "first time"; none 4
part b; said "red again: src/i.test.ts > works (in b)"; none 5
echo "ok: packages, other branches, and passes of something else are kept apart"

git checkout -qb names
printf '%b\n' 'FAILED tests/test_a.py::test_one - assert 0' 'FAILED tests/test_a.py::test_p[a b] - x' 'FAILED tests/test_a.py::test_p[a c]' 'ERROR tests/test_a.py::fixture' \
  '--- FAIL: TestGo (0.01s)' 'FAIL\tpkg/b [build failed]' 'FAIL\tpkg/c\t0.1s' 'not ok 3 - counts' 'not ok 4 - later # TODO' '✖ node says no (1.5ms)' 'FAIL: a script' 'ERROR: test_x (mod.Case)' \
  ' FAIL  |web| src/a.test.tsx > b' ' FAIL  test/c.test.ts [ test/c.test.ts ]' 'a FAIL in a sentence' 'ok 5 - fine' \
  'FAIL src/d.test.js (5.2 s)' '  ● cart › adds' '  ● Console' '  ● Validation Warning:' 'FAIL web src/e.test.js' '  ● Test suite failed to run' \
  'FAILED tests/test_a.py::test_m[a - b] - x' 'FAILED tests/test_a.py::test_m[a - c] - x' 'packages/api test: FAILED tests/test_z.py::z - x' 'web:test: --- FAIL: TestTurbo' > "$tmp/log"
commit; red; said "18 test(s) red for the first time"
printf 'FAIL src/d.test.js\n  ● cart › removes\n' > "$tmp/log"; commit; red; said "1 test(s) red for the first time"; none 5
printf 'FAILED t.py::a\033]0;owned\a\033[31mb\001\n' > "$tmp/log"; commit; red; commit; red; said "red again: t.py::ab"
! LC_ALL=C grep -q $'[\001-\010\033]' "$tmp/err" || fail "control characters"; none 6
seq -f 'FAILED many.py::t%g' 30 > "$tmp/log"; commit; red; commit; red; said "and 19 more"; none 7; commit; red; said "and 9 more"; none 8
echo "nothing that names a test" > "$tmp/log"; commit; red; [[ ! -s $tmp/err ]] || fail "said: $(cat "$tmp/err")"
echo 'FAILED t.py::x' > "$tmp/log"
for rc in 75 96 124 137 143; do red; [[ ! -s $tmp/err ]] || fail "exit $rc counted"; done; rc=1
FCC_RED=0 red; [[ ! -s $tmp/err ]] || fail "FCC_RED=0"
"$worker" red off; red; [[ ! -s $tmp/err ]] || fail "off"; "$worker" red on; red; said "first time"
git checkout -q main; red; [[ ! -s $tmp/err ]] || fail "main counted"
! "$worker" red 1 HEAD "$tmp/none" x 2> /dev/null || fail "a log that is not there"
echo "ok: names of tests, no result, off and main"

# A worker that cannot start leaves the test free for the next try.
git checkout -q names; echo more >> file; git commit -qam "not on GitHub"; asks=$(wc -l < "$tmp/asked")
cmd=unseen red; said "is not on GitHub: push first"; none 8; [[ $(wc -l < "$tmp/asked") == "$asks" ]] || fail "asked for nothing"
git push -q origin HEAD; FCC_RED_KIND=nosuch red; said "a cloud worker called"; none 8; [[ -s $tmp/jobs/.red/failed.log ]] || fail "why it did not start"
red; said "a cloud worker called"; none 9
echo "ok: a start that failed is tried again"

# The window hears once that the worker is done.
printf '#!/usr/bin/env bash\ncat >> "$FAKE/mail"; echo >> "$FAKE/mail"; echo "$*" >> "$FAKE/mail-to"\n' > "$tmp/helper"
cp "$tmp/helper" "$tmp/bin/fcc-cue"
"$tmp/bin/fcc-worker" _server_refresh; [[ ! -e $tmp/mail ]] || fail "mail before the end"
git clone -q "$tmp/hub.git" "$tmp/vm"; (cd "$tmp/vm" && git checkout -q "fcc-cloud/$id" 2>/dev/null || git -C "$tmp/vm" checkout -qb "fcc-cloud/$id" origin/Feat/Shop_chat
  cd "$tmp/vm" && git commit -q --allow-empty -m "FCC-CLOUD $id done" -m report && git push -q origin "HEAD:refs/heads/fcc-cloud/$id")
for _ in 1 2 3; do "$tmp/bin/fcc-worker" _server_refresh; sleep .5; done
[[ $(cat "$tmp/mail-to") == "send 11111111-window" ]] && grep -q "$id .*is over: done.*«test/shop.test.ts > cart > adds one»" "$tmp/mail" || fail "mail: $(cat "$tmp/mail" "$tmp/mail-to" 2>&1)"
echo "ok: the window hears it once"

# Before a worker starts, the same command runs where the branch began.
rm -f "$tmp/mail" "$tmp/mail-to"; echo 99 > "$tmp/jobs/.cloud/.max"   # no worker waits for its turn
asked() { wc -l < "$tmp/asked"; }
mails() { [[ $(cat "$tmp/mail-to" 2>/dev/null | wc -l) == "$1" ]] || fail "not $1 messages: $(cat "$tmp/mail" 2>&1)"; }
begin() { cmd="pnpm test $1"; git checkout -q main; git checkout -qb "$1"; echo "FAILED $1.py::x" > "$tmp/log"; git commit -q --allow-empty -m "$1"; commit; red; said "first time"; commit; }
# The brief arrives a moment after the start.
briefed() { for _ in $(seq 50); do (( $(grep -cF -- "$1" "$tmp/briefs") < ${2:-1} )) || return 0; sleep .1; done; fail "not in the brief: $1"; }
waiting() { for _ in $(seq 50); do (( $(asked) == $1 )) && return; sleep .1; done; fail "main was not asked"; }
n=$(jobs) a=$(asked) began=$(git rev-parse main)
begin green; red; none $((n += 1)); mails 1
[[ $(tail -n 1 "$tmp/asked") == "0||$repo|test|-s|$began|-t|1800|pnpm test green|" ]] || fail "asked: $(tail -n 1 "$tmp/asked")"
briefed "At ${began:0:12}, where the branch began, this test passed: the cause is in \`git diff ${began:0:12}...HEAD\`"
grep -qE '^The cloud worker [0-9]{4}-[0-9]{6}-fix-green[a-z0-9-]* repairs .* leave this test and its code alone .*«green.py::x»' "$tmp/mail" || fail "mail: $(cat "$tmp/mail")"
main 1 "FAILED other.py::x\n"; begin fresh; red; none $((n += 1)); mails 2
briefed "the same command was red too, but this test was not seen there"
echo "ok: green where the branch began: a worker, and it knows the commit"

main 1 "FAILED old.py::x\n"; begin old; red; none "$n"; mails 3; a=$(asked)
tail -n 2 "$tmp/mail" | grep -q "red before your branch began, at ${began:0:12}.*default branch.*a branch of its own.*«old.py::x»" || fail "mail: $(cat "$tmp/mail")"
red; said "red before this branch began too"; commit; red; said "red before this branch began too"; none "$n"; mails 3
[[ $(asked) == "$a" ]] || fail "main was asked again"
printf 'FAILED old.py::x\nFAILED old.py::mine\n' > "$tmp/log"; red; commit; red; said "What the branch began with is known already"; none $((n += 1)); mails 4
tail -n 2 "$tmp/mail" | grep -q "«old.py::mine»" || fail "the rest: $(cat "$tmp/mail")"
main 1 "FAILED mix.py::x\n"; git checkout -q main; git checkout -qb mix; cmd="pnpm test mix"; printf 'FAILED mix.py::x\nFAILED mix.py::mine\n' > "$tmp/log"
git commit -q --allow-empty -m mix; commit; red; commit; red; none $((n += 1)); mails 6
briefed '- mix.py::mine'; ! grep -qxF -- '- mix.py::x' "$tmp/briefs" || fail "the worker did not get the rest alone"
echo "ok: red where the branch began: no worker, one message, and it is asked once"

i=0
for rc in 75 96 124 143 1; do   # the last one says nothing
  main "$rc" "$( ((rc == 1)) || echo "FAILED none$i.py::x")"; rc=1; begin "none$i"; red; none $((n += 1)); i=$((i + 1))
  briefed 'was not checked, there was no result' "$i"
done
echo "ok: no result: a worker, and it knows that"

main 0; m=$(wc -l < "$tmp/mail-to")
touch "$tmp/hold"; begin moves; a=$(asked); red; waiting $((a + 1)); red; said "being checked already"
# The claim lives as long as its process, not for ten minutes.
sed -i -E 's/("id": "", "start": "[^"]*", "time": )[0-9]+/\1'$(($(date +%s) - 7200))/ "$tmp/jobs/.red/book.json"; red; said "being checked already"
commit; rm "$tmp/hold"; none "$n"; mails "$m"
touch "$tmp/hold"; cmd=moves2; red; waiting $((a + 2)); echo edit >> file; rm "$tmp/hold"; none "$n"; mails "$m"; git checkout -q file
touch "$tmp/hold"; cmd=moves3; red; waiting $((a + 3))
pkill -KILL -f -- "--start $tmp/jobs/.red/start-" || fail "no process"; sleep .2; red; said "a cloud worker called"; waiting $((a + 4))
for d in "$tmp"/jobs/.red/start-*; do flock -n "$d/alive" true && rm -r "$d"; done   # what the dead one left
rm "$tmp/hold"; none $((n += 1)); mails $((m + 1))
echo "ok: a window that goes on meanwhile keeps the worker away, and a claim lives as long as its process"

m=$(wc -l < "$tmp/mail-to"); touch "$tmp/hold"; begin calm; a=$(asked); red; waiting $((a + 1)); rc=0 red; rm "$tmp/hold"; none "$n"; mails "$m"
touch "$tmp/hold"; begin off; a=$(asked); red; waiting $((a + 1)); "$worker" red off; rm "$tmp/hold"; none "$n"; mails "$m"; "$worker" red on
echo 1 > "$tmp/jobs/.cloud/.max"; begin line; red; none $((n += 1)); mails $((m + 1))
line=$(basename "$(ls -d "$tmp"/jobs/.cloud/*-fix-line-*)"); [[ -e $tmp/jobs/.cloud/$line/queued ]] || fail "it does not wait"
rc=0 cmd="pnpm typecheck" red; [[ -e $tmp/jobs/.cloud/$line/queued ]] || fail "stopped by a run of something else"
rc=0 red; said "$line is stopped"; stopped "$line"
echo 99 > "$tmp/jobs/.cloud/.max"
red; said "first time"; commit; red; none $((n += 1)); mails $((m + 2))   # the stopped one keeps no claim
echo "ok: a test that passes meanwhile gets no worker, and one that waits in the line is stopped"

# A name that differs from run to run is one name; the worker still gets the lines of it.
again() {  # FIRST SECOND: is it the same test?
  printf '%s\n' "$1" > "$tmp/log"; commit; red; said "first time"; printf '%s\nits own output %s\n' "$2" "$n" > "$tmp/log"; commit; red; }
git checkout -q main; git checkout -qb same-name; git commit -q --allow-empty -m same
again 'FAIL: start: /tmp/tmp.7MbnZQ7s8p/repo cannot go' 'FAIL: start: /tmp/tmp.aaBBcc1122/repo cannot go'; said "red again: FAIL: start: /tmp/tmp.TEMP/repo cannot go"; none $((n += 1))
briefed "> its own output $((n - 1))"; briefed '> FAIL: start: /tmp/tmp.aaBBcc1122/repo cannot go'
again 'FAIL: b /var/folders/x1/y2z/T/shop-aB3xK9/f localhost:41233 (0.3s)' 'FAIL: b /var/folders/x1/y2z/T/shop-9zQ1xy/f localhost:39999 (12ms)'; said "red again"; none $((n += 1))
apart() { again "$@"; said "first time"; none "$n"; }
apart 'not ok 1 - handles 404' 'not ok 1 - handles 500'
apart 'FAILED t.py::test_p[a b] - x' 'FAILED t.py::test_p[a c] - x'
apart 'FAIL: t1' 'FAIL: t2'
apart 'FAIL: /tmp/shop-tests1/x' 'FAIL: /tmp/shop-tests2/x'
apart 'FAIL: /tmp/shop/cart-AbC123.sh' 'FAIL: /tmp/shop/cart-AbC124.sh'
apart 'FAIL: takes 4111111111111111' 'FAIL: takes 4242424242424242'
apart 'FAIL: gives up after 5s' 'FAIL: gives up after 10s'
apart 'FAIL: waits 100ms' 'FAIL: waits 300ms'
apart 'FAIL: http://localhost:80/' 'FAIL: http://localhost:443/'
apart 'FAIL: db on localhost:15432' 'FAIL: db on localhost:16379'
for pair in v1rc10:v1rc11 v1b100:v1b200 CssSvg:CssXml HtmlCss2:HtmlCss3 caseA100:caseA200 OAuth1:OAuth2 MyApp1:MyApp2 MyApp2024:MyApp2025 getURL:getAPI DbUser:DbPost getX1:getY1; do
  apart "FAIL: /tmp/test-${pair%:*}/x" "FAIL: /tmp/test-${pair#*:}/x"
  apart "FAILED t.py::d[/tmp/x-${pair%:*}]" "FAILED t.py::d[/tmp/x-${pair#*:}]"
done
apart 'FAIL: retries (100ms) twice' 'FAIL: retries (300ms) twice'
apart 'FAIL: /tmp/test-UserCard/x' 'FAIL: /tmp/test-UserList/x'
apart 'FAIL: /tmp/api-v1beta/x' 'FAIL: /tmp/api-v2beta/x'
apart 'FAILED t.py::d[2024-02-29T10:00:00Z]' 'FAILED t.py::d[2023-12-31T23:59:59Z]'
apart 'FAILED t.py::id[0b0e7a4e-2d1c-4b8e-9f00-aabbccddeeff]' 'FAILED t.py::id[1b0e7a4e-2d1c-4b8e-9f00-aabbccddeeff]'
apart ' FAIL  src/w.test.ts > debounce > waits 100ms' ' FAIL  src/w.test.ts > debounce > waits 300ms'
cmd="bash /tmp/tmp.7MbnZQ7s8p/t.sh"; printf 'FAIL /tmp/tmp.7MbnZQ7s8p/t.test.js\n' > "$tmp/log"; commit; red
rc=0 cmd="vitest run /tmp/tmp.zzYYxx1122/t.test.js" red; commit; red; said "first time"; none "$n"   # covers() knows the name too
echo "ok: what differs between two runs is no part of a name, what tells two tests apart is"

# What a check script ran below the main folder goes there first; `fcc-worker test` always runs in the main folder.
unset cmd; mkdir -p "my pkg"; echo 'FAILED sub.py::x' > "$tmp/log"
sub() { (cd "my pkg" && red); }
sub; commit; sub; none $((n += 1)); tail -n 2 "$tmp/asked" | tr '\n' ' ' | grep -qF "|$repo/my pkg|test|-s|$began|-t|1800|cd 'my pkg/' || exit 1 pnpm test shop|" || fail "asked: $(tail -n 2 "$tmp/asked")"
export FCC_CLOUD_OWN=x; cmd="pnpm test own"; echo 'FAILED sub.py::y' > "$tmp/log"; sub; commit; sub; none $((n += 1)); unset FCC_CLOUD_OWN
[[ $(tail -n 1 "$tmp/asked") == "0||$repo/my pkg|test|-s|$began|-t|1800|pnpm test own|" ]] || fail "asked: $(tail -n 1 "$tmp/asked")"
echo "ok: a run in a folder"

# A pass while the swarm call is still going: it has no id to stop yet.
echo 1 > "$tmp/jobs/.cloud/.max"; rm -f "$tmp/mail-to" "$tmp/mail"; n=$(jobs)
fix() { basename "$(ls -d "$tmp"/jobs/.cloud/*-fix-"$1"-*)"; }
claims() { grep -cF -- "\"$1\"" "$tmp/jobs/.red/book.json" || true; }
touch "$tmp/slow"; rm -f "$tmp/swarming"; begin late; red
for _ in $(seq 100); do [[ ! -e $tmp/swarming ]] || break; sleep .1; done; [[ -e $tmp/swarming ]] || fail "no swarm"
rc=0 red; rm "$tmp/slow"; none $((n += 1)); late=$(fix late); stopped "$late"; mails 0; [[ $(claims "$late") == 0 ]] || fail "the claim stays"
commit; red; said "first time"; commit; red; said "a cloud worker called"; none $((n += 1))
echo "ok: a pass while the worker is starting stops it and gives the test back"

# Red again, then passed and red once while main is asked: that is the first time, no worker.
touch "$tmp/hold"; begin flaky; a=$(asked); red; waiting $((a + 1)); rc=0 red; red; said "first time"; rm "$tmp/hold"; none "$n"
echo "ok: red once after a pass starts nothing"

# A passing run does not wait for the stop of a worker.
echo 0 > "$tmp/jobs/.cloud/.max"; begin busy; red; none $((n += 1)); busy=$(fix busy)
[[ -e $tmp/jobs/.cloud/$busy/queued ]] || fail "it does not wait"
mkdir -p "$tmp/jobs/.server"; flock -o "$tmp/jobs/.server/.asking" sleep 40 & holder=$!; sleep .3
was=$SECONDS; rc=0 red; said "$busy is stopped"; (( SECONDS - was < 15 )) || fail "the passing run waited $((SECONDS - was)) s"
kill "$holder"; stopped "$busy"; echo 99 > "$tmp/jobs/.cloud/.max"
echo "ok: a passing run does not wait for the stop"

# What main said is the same for a window in a folder below the main one.
export FCC_CLOUD_OWN=x; main 1 "FAILED old.py::deep\n"; cmd="pnpm test deep"
git checkout -q main; git checkout -qb deep-root; echo 'FAILED old.py::deep' > "$tmp/log"; commit; red; commit; red; none "$n"; a=$(asked)
git checkout -q main; git checkout -qb deep-sub; mkdir -p "my pkg"; commit; sub; commit; sub; said "red before this branch began too"; none "$n"
[[ $(asked) == "$a" ]] || fail "main was asked again"
unset FCC_CLOUD_OWN cmd
echo "ok: the folder of the caller does not make a red test of main new"

# A book of another shape is no error.
printf '{"before":{"x":5},"red":{"y":"z","w":{"time":9999999999}},"workers":[1]}' > "$tmp/jobs/.red/book.json"
git checkout -qb shapes; commit; echo 'FAILED t.py::shape' > "$tmp/log"; red; said "first time"; commit; red; said "red again: t.py::shape"; none $((n += 1))
echo "ok: entries of another shape are left out"
