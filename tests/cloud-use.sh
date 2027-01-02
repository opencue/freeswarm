#!/usr/bin/env bash
# `fcc-worker use`: the owner says which accounts new cloud jobs and tests go to. And a test whose way to GitHub broke asks again later.
# Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp"/*/.cloud/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_BEGIN FCC_CLOUD_STUCK FCC_CLOUD_RESTART FCC_CLOUD_HELPER FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_MACHINES FCC_CLOUD_MACHINES_ALL FCC_CLOUD_TESTS FCC_CLOUD_TESTS_DAY FCC_CLOUD_WHOLE
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_REUSE=0 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_SESSIONS FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cloud=$tmp/hand/.cloud now=1800000000
repo=$tmp/repo

# A profile folder is signed in to an account, and its owner trusts the repository or not.
signed() {  # FOLDER UUID [true|false]
  mkdir -p "$1"; echo private-token > "$1/.credentials.json"
  printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"%s","organizationUuid":"o","emailAddress":"me@example.org"},"projects":{"%s":{"hasTrustDialogAccepted":%s}}}' "$2" "$repo" "${3:-true}" > "$1/.claude.json"
}
of() { printf '%so' "$1" | sha256sum | cut -c1-16; }
one=$tmp/.claude-accounts/one two=$tmp/.claude-accounts/me@example.org three=$tmp/.config/cue/runtime/third/claude
A=$(of private-a) B=$(of private-b) C=$(of private-c)
signed "$one" private-a; signed "$two" private-b; signed "$three" private-c

# The count and the line with the functions themselves, records made by hand and a clock that stands still, as in cloud-line.sh.
sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
real=$(command -v date)
cat > "$tmp/date" <<STUB
#!/usr/bin/env bash
[[ "\$*" != +%s || ! -s $tmp/clock ]] || exec cat "$tmp/clock"
exec "$real" "\$@"
STUB
python=$(command -v python3)
cat > "$tmp/python3" <<STUB
#!/usr/bin/env bash
echo x >> "$tmp/pythons"; exec "$python" "\$@"
STUB
chmod +x "$tmp/date" "$tmp/python3"
clock() { now=$((now + $1)); echo "$now" > "$tmp/clock"; }
lib() { bash -c 'set -u; . "$1"; shift; "$@"' "$src/fcc-cloud" "$tmp/lib.sh" "$@"; }
fresh() { rm -rf "$tmp/hand"; mkdir -p "$cloud/.plan" "$tmp/hand/.server"; echo 500 > "$cloud/.max"; i=0; clock 100000; }
job() {  # NAME CONFIG [LINE...] → id; started now. Without account=, like a record from before.
  i=$((i + 1)); id=$(printf '0101-%06d-%s-%04x' "$i" "$1" "$i"); mkdir "$cloud/$id"
  { printf 'name=%s\naccess=write\nlean=1\nstore=%s/.git\nconfig=%s\nstarted=%s\n' "$1" "$repo" "$2" "$now"; [[ $# -lt 3 ]] || printf '%s\n' "${@:3}"; } > "$cloud/$id/job"
}
waits() { job "$@"; touch "$cloud/$id/queued"; }
works() { local n; for n in $(seq "$1"); do job "w$n" "$2" session=s; printf 'is=s beat \nlooked=%s\n' "$now" > "$cloud/$id/beat"; done; }   # HOW-MANY CONFIG
number() { printf 'sessions=%s\nchanged=%s\nlowered=%s\nwhy=\nfailed=\n' "$2" "$((now + 1))" "${3:-0}" > "$cloud/.sessions-$1"; }   # ACCOUNT N [LOWERED]; changed after all starts, so that none raises it
knows() { [[ $(sed -n 's/^sessions=//p' "$cloud/.sessions-$1" 2> /dev/null) == "$2" ]] || fail "$3: $(tail -n 9 "$cloud"/.sessions* 2>&1)"; }
plan() { echo "$2 $((now + ${4:-3600})) $3 $((now + ${5:-300000}))" > "$cloud/.plan/$1"; }   # ACCOUNT HOURS WEEK
share() { printf '%s\n' "$@" > "$cloud/.accounts"; }
places() { bash "$src/fcc-cloud" _places > "$tmp/out"; }
last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
goes() {  # ID ACCOUNT CONFIG WHAT: it gets a place, and there
  lib take "$1" || fail "$4: no place"
  [[ $(last "$1" config) == "$3" && $(last "$1" account) == "$2" && ! -e $cloud/$1/queued ]] || fail "$4: $(cat "$cloud/$1/job")"
}
stays() { ! lib take "$1" || fail "$2: it started: $(cat "$cloud/$1/job")"; [[ -e $cloud/$1/queued && -z $(last "$1" asked_account) ]] || fail "$2: $(cat "$cloud/$1/job")"; }

host() { i=$((i + 1)); id=$(printf '0101-%06d-host-%04x' "$i" "$i"); mkdir "$cloud/$id"; touch "$cloud/$id/up"  # CONFIG ACCOUNT
  printf 'kind=host\nurl=u\nstore=%s\nmodel=haiku\nconfig=%s\naccount=%s\nversion=%s\nstarted=%s\nidle=600\nlife=3000\nper=5\nsession=s\n' "$repo/.git" "$1" "$2" "$version" "$now" > "$cloud/$id/job"; }
version=$(lib eval 'declare -f host_script test_script | sha256sum | cut -c1-12')
machine() {  # → HOST NEW, as a test on the first account gets them
  rc=0; lib eval "declare -A load=() mem=(); machines=() store='$repo/.git' url=u account=$A config='$one' model=haiku per=5 avoid='' sha=s secs=60 idle=600 life=3000 beat=120; take_test 0 true" > "$tmp/out" 2> "$tmp/err" || rc=$?
  read -r _ h new < "$tmp/out" || h="" new=""
}
busy() { i=$((i + 1)); mkdir "$cloud/$(printf '0101-%06d-test-%04x' "$i" "$i")"; printf 'kind=test\nhost=%s\nmem=900\ncaller=%s\nsince=%s\nstarted=%s\n' "$1" "$$" "$(lib since "$$")" "$now" > "$cloud/$(printf '0101-%06d-test-%04x' "$i" "$i")/job"; }   # HOST
use() { rc=0; "$src/fcc-worker" use "$@" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
two_of() { fresh; share "$A" "$B"; number "$A" 10; number "$B" 10; }

# The words, and what is kept.
two_of; use; [[ $rc == 0 ]] && grep -q '^use: auto' "$tmp/out" && [[ ! -e $cloud/.use ]] || fail "alone it only tells: $(cat "$tmp/out" "$tmp/err")"
use one; [[ $rc == 0 && $(cat "$cloud/.use") == "jobs $A" ]] && grep -q "only to one (${A:0:8}), new test machines open on the other" "$tmp/out" || fail "one: $(cat "$tmp/out" "$tmp/err")"
bash "$src/fcc-cloud" accounts > "$tmp/out"; grep -q '^use: new jobs go only to one' "$tmp/out" || fail "the list does not say it"
use "$B" all until "@$((now + 3600))"; [[ $rc == 0 && $(head -n 2 "$cloud/.use") == "jobs $B"$'\n'"tests $B" ]] && grep -qx "until $((now + 3600))" "$cloud/.use" && ! grep -q '@' "$tmp/out" || fail "all until: $(cat "$cloud/.use" "$tmp/out")"
kept=$(cat "$cloud/.use")
for bad in "nobody" "third" "one until 25:99" "one until" "all" "auto one"; do use $bad; [[ $rc != 0 && $(cat "$cloud/.use") == "$kept" ]] || fail "use $bad: $rc $(cat "$tmp/out")"; done
use auto; [[ $rc == 0 && ! -e $cloud/.use ]] || fail auto
fresh; use one; [[ $rc != 0 && ! -e $cloud/.use ]] || fail "nobody shares"
# A folder of that name goes before what stands behind an @; two accounts behind one @ are no answer.
p=$tmp/.config/cue/runtime; signed "$p/x@four/claude" private-a; signed "$p/y@four/claude" private-b; signed "$p/z@one/claude" private-b
two_of; use four; [[ $rc != 0 && ! -e $cloud/.use ]] && grep -q 'more than one account' "$tmp/err" || fail "two accounts: $(cat "$tmp/out" "$tmp/err")"
use one; [[ $rc == 0 && $(cat "$cloud/.use") == "jobs $A" ]] || fail "the folder goes first: $(cat "$tmp/err")"
rm -r "$p/x@four" "$p/z@one"; use four; [[ $rc == 0 && $(cat "$cloud/.use") == "jobs $B" ]] || fail "behind the @: $(cat "$tmp/err")"; rm -r "$p/y@four"
echo "ok: the words"

# Jobs: to the chosen account though there is room here, and they wait while it is full.
two_of; echo "jobs $B" > "$cloud/.use"; waits a "$one"; goes "$id" "$B" "$two" "to the chosen one"
two_of; echo "jobs $B" > "$cloud/.use"; works 10 "$two"; waits a "$one"; stays "$id" "the chosen one is full"
echo "jobs $B"$'\n'"until $((now - 1))" > "$cloud/.use"; goes "$id" "$A" "$one" "its time is over"
two_of; echo "jobs $B" > "$cloud/.use"; waits a "$two"; goes "$id" "$B" "$two" "at home on the chosen one"
two_of; echo "jobs $A" > "$cloud/.use"; plan "$A" 5 50 3600 475200; plan "$B" 5 82 3600 80000; waits a "$one"; goes "$id" "$A" "$one" "before the week that ends first"
# What cannot go there is not held up: bound to its account, no trust there, a plan used up, a no an hour ago.
two_of; echo "jobs $B" > "$cloud/.use"; waits a "$one" share=own; goes "$id" "$A" "$one" "a bound one"
signed "$two" private-b false; two_of; echo "jobs $B" > "$cloud/.use"; waits a "$one"; goes "$id" "$A" "$one" "no trust there"; signed "$two" private-b
two_of; echo "jobs $B" > "$cloud/.use"; plan "$B" 5 99; waits a "$one"; goes "$id" "$A" "$one" "its plan is used up"
two_of; echo "jobs $B" > "$cloud/.use"; echo "$now no" > "$cloud/.refused-$B"; waits a "$one"; goes "$id" "$A" "$one" "it refused"
# One that waits for the chosen account does not ride along here, and closes no test machine here.
ride() { two_of; number "$A" 12; works 8 "$one"; works 10 "$two"; echo "jobs $B" > "$cloud/.use"; waits a "$one" share=own time=900; x=$id; echo x > "$cloud/$id/brief"
  for n in 1 2 3; do waits "r$n" "$one" time=900 "$@"; echo x > "$cloud/$id/brief"; done; lib take "$x" || fail "a bound one has a place here"; FCC_CLOUD_CREW=auto lib crew "$x" || fail crew; n=$(last "$x" mates | wc -w); }
ride; [[ $n == 0 ]] || fail "$n ride along on the account they were kept from"
ride share=own; [[ $n -gt 0 ]] || fail "bound ones ride along as before"
export FCC_CLOUD_YIELD=0
idle() { two_of; works 4 "$one"; works 10 "$two"; for n in 1 2 3 4 5 6; do host "$one" "$A"; done; clock 300; echo "jobs $B" > "$cloud/.use"; waits q "$one" "$@"; }
idle; ! lib idle_machine "$id" > "$tmp/out" || fail "a machine is closed for a job that waits elsewhere"
idle share=own; lib idle_machine "$id" > "$tmp/out" || fail "a bound one gets the place of an idle machine"
unset FCC_CLOUD_YIELD
echo "ok: jobs go where they are told"

# Tests: with `use B` on the machines of the others while those have room, also when jobs wait; with `all` only on B.
at() { [[ $rc == 0 && $new == 1 && $(last "$h" account) == "$1" && $(last "$h" config) == "$2" ]] || fail "$3: $rc $h $(cat "$tmp/err")"; }
two_of; echo "jobs $B" > "$cloud/.use"; machine; at "$A" "$one" "a test beside the jobs"
two_of; echo "jobs $A" > "$cloud/.use"; machine; at "$B" "$two" "a test makes room for the jobs"
two_of; echo "jobs $A" > "$cloud/.use"; works 10 "$two"; machine; at "$A" "$one" "the others are full"
two_of; echo "jobs $B" > "$cloud/.use"; plan "$A" 5 50 3600 475200; plan "$B" 5 82 3600 80000; machine; at "$A" "$one" "the week that ends first is for the jobs"
two_of; echo "jobs $B" > "$cloud/.use"; works 10 "$two"; for n in 1 2 3 4 5 6; do host "$one" "$A"; busy "$id"; busy "$id"; busy "$id"; busy "$id"; busy "$id"; done; waits q "$one"; machine; at "$A" "$one" "jobs that wait for the other account take no place from the tests"
two_of; printf 'jobs %s\ntests %s\n' "$B" "$B" > "$cloud/.use"; host "$one" "$A"; x=$id; machine; at "$B" "$two" "all: not on a machine that is open here"
[[ ! -s $cloud/$x/state ]] || fail "all: the machine here was closed for nothing"
two_of; printf 'jobs %s\ntests %s\n' "$B" "$B" > "$cloud/.use"; works 10 "$two"; machine; [[ $rc == 75 ]] && grep -q 'no place now' "$tmp/err" && ! compgen -G "$cloud/*-host-*" > /dev/null || fail "all: that one is full: $rc $(cat "$tmp/err")"
two_of; printf 'jobs %s\ntests %s\n' "$B" "$B" > "$cloud/.use"; plan "$B" 5 99; machine; at "$A" "$one" "all: its plan is used up"
echo "ok: tests go where they are told"

# A line to GitHub that breaks: again at once, then "no place now", so that the caller comes back. A no of GitHub stays a no.
fresh; rm "$tmp/clock" "$tmp/date"; now=$(date +%s)
git init -q --bare "$tmp/hub.git"; git init -q "$repo"; cd "$repo"; echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
printf '#!/usr/bin/env bash\necho "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"\n' > "$tmp/claude"; chmod +x "$tmp/claude"
git_=$(command -v git)
cat > "$tmp/git" <<STUB
#!/usr/bin/env bash
[[ " \$* " != *" push "*-test-* || " \$* " == *" :refs/"* ]] || { echo "\$*" >> "$tmp/pushes"; cat "$tmp/broken" >&2; exit 1; }
exec "$git_" "\$@"
STUB
chmod +x "$tmp/git"
push() { : > "$tmp/pushes"; echo "$1" > "$tmp/broken"; rc=0; FCC_CLOUD_PUSH_WAIT=0 CLAUDE_CONFIG_DIR=$one bash "$src/fcc-cloud" test true > "$tmp/out" 2> "$tmp/err" || rc=$?; }
push "send-pack: unexpected disconnect while reading sideband packet"
[[ $rc == 75 && $(wc -l < "$tmp/pushes") == 4 ]] && grep -q 'no place now: GitHub' "$tmp/err" || fail "a broken line: $rc $(wc -l < "$tmp/pushes") $(cat "$tmp/err")"
! compgen -G "$cloud/*-test-*" > /dev/null && ! compgen -G "$cloud/*-host-*" > /dev/null || fail "something stays behind: $(ls "$cloud")"
grep -q -- '--git-dir=.*/push.git push' "$tmp/pushes" || fail "it is not sent from a small store: $(cat "$tmp/pushes")"
push "remote: Permission to x denied"; [[ $rc == 96 && $(wc -l < "$tmp/pushes") == 1 ]] || fail "a no: $rc $(cat "$tmp/err")"
push "fatal: unable to access 'x': The requested URL returned error: 403"; [[ $rc == 96 && $(wc -l < "$tmp/pushes") == 1 ]] || fail "403: $rc $(cat "$tmp/err")"
echo "ok: a test whose way to GitHub broke"
