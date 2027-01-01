#!/usr/bin/env bash
# Cloud jobs and test machines of several Claude accounts: each learns its own number, and accounts that share take over what has no
# place on its own one. Claude is a fake and GitHub a local repository: no network, no model.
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

# How many share a machine: each place on the other account takes one of those that wait, and only the rest is packed together.
rides() {  # WAITING MATES WHAT
  local n first
  fresh; share "$A" "$B"; number "$A" 12; works 8 "$one"; number "$B" 12; works 4 "$two"   # one place here, five there
  waits first "$one" time=900; first=$id; echo x > "$cloud/$id/brief"
  for n in $(seq "$1"); do waits "r$n" "$one" time=900; echo x > "$cloud/$id/brief"; done
  lib take "$first" && [[ $(last "$first" config) == "$one" ]] || fail "$3: the first does not start here: $(cat "$cloud/$first/job")"
  FCC_CLOUD_CREW=auto lib crew "$first" || fail "$3"
  n=$(last "$first" mates | wc -w); [[ $n == "$2" ]] || fail "$3: $n ride along, not $2"
}
rides 20 7 "many wait"; rides 7 2 "two too many"; rides 5 0 "a place for each, here or there"
signed "$two" private-b false; rides 5 5 "the other account does not trust the repository"; signed "$two" private-b
echo "ok: places of the other account count for those who share a machine"

# The week's plan: a day and a half of it gone is a fifth; what may wait waits when half is used, and goes when the week is new.
pace() { lib eval "NOW=$now; plan_pace $A; echo \"\$FAST \${OUT:-0}\""; }
fresh; echo "5 $((now + 3600)) 50 $((now + 475200))" > "$cloud/.plan/$A"; [[ $(pace) == "1 $((now + 129600))" ]] || fail "the pace: $(pace)"
waits idle "$one" priority=low; x=$id; waits plain "$one"; y=$id
[[ $(lib next_job) == "$y" ]] || fail "what may wait goes first"; rm "$cloud/$y/queued"
! lib next_job > "$tmp/out" || fail "what may wait started: $(cat "$tmp/out")"
places; grep -q '1 with low priority wait until the plan has room' "$tmp/out" || fail "nobody says why it waits: $(cat "$tmp/out")"
sed -i "s/^started=.*/started=$((now - 50000))/" "$cloud/$x/job"; [[ $(lib refresh "$x") == queued ]] || fail "it was given up while it waited"
echo "5 $((now + 3600)) 25 $((now + 475200))" > "$cloud/.plan/$A"; [[ $(pace) == "0 "* && $(lib next_job) == "$x" ]] || fail "within the pace: $(pace)"
echo "5 $((now + 3600)) 50 $((now - 1))" > "$cloud/.plan/$A"; [[ $(pace) == "0 0" && $(lib next_job) == "$x" ]] || fail "a new week: $(pace)"
echo "5 $((now + 3600)) 9 $((now + 600000))" > "$cloud/.plan/$A"; [[ $(pace) == "0 0" ]] || fail "the first hours: $(pace)"
# Released after days it goes behind what is urgent, and the loop is still there to start it.
fresh; echo "5 $((now + 3600)) 50 $((now + 475200))" > "$cloud/.plan/$A"; waits idle "$one" priority=low queued_at=$((now - 99999)); x=$id
! lib next_job > /dev/null || fail "it started in haste"; [[ $(lib held_jobs) == "$x" ]] || fail "nobody waits for the new week: $(lib held_jobs)"
echo "5 $((now + 3600)) 20 $((now + 475200))" > "$cloud/.plan/$A"; waits soon "$one" priority=high; [[ $(lib next_job) == "$id" ]] || fail "before what is urgent"
# Another account that shares and is not in haste takes it; one that is in haste does not.
rm "$cloud/$id/queued"; share "$A" "$B"; echo "5 $((now + 3600)) 50 $((now + 475200))" > "$cloud/.plan/$A"; echo "5 $((now + 3600)) 5 $((now + 475200))" > "$cloud/.plan/$B"
goes "$x" "$B" "$two" "the calm account"
waits stuck "$one" priority=low share=own; ! lib next_job > /dev/null && [[ $(lib held_jobs) == "$id" ]] || fail "one that may not move is not held"
fresh; share "$A" "$B"; number "$A" 10; works 10 "$one"; echo "5 $((now + 3600)) 20 $((now + 475200))" > "$cloud/.plan/$A"; echo "5 $((now + 3600)) 60 $((now + 475200))" > "$cloud/.plan/$B"
waits idle "$one" priority=low; stays "$id" "the other account is in haste"; waits plain "$one"; goes "$id" "$B" "$two" "what may not wait"
echo "ok: the week's plan is shared out"

# A week that is nearly over is used first, for what is left of it is lost: B has 18 % left and a day, A has room too.
ends() { fresh; share "$A" "$B"; plan "$A" 5 50 3600 475200; plan "$B" 5 "$1" 3600 "$2"; waits soon "${3:-$one}"; }   # WEEK SECONDS [CONFIG]
ends 82 80000; goes "$id" "$B" "$two" "the week that ends first"
# A login of the same account that is over stands before it in the list, and is not taken.
over=$tmp/.claude-accounts/a-over; signed "$over" private-b; echo '{"claudeAiOauth":{"accessToken":"x","refreshToken":"","expiresAt":1000}}' > "$over/.credentials.json"
ends 82 80000; goes "$id" "$B" "$two" "not with a login that is over"
echo '{"claudeAiOauth":{"accessToken":"x","refreshToken":"y","expiresAt":1000}}' > "$over/.credentials.json"; ends 82 80000; goes "$id" "$B" "$over" "one that can be renewed"; rm -r "$over"
ends 92 80000; goes "$id" "$B" "$two" "on the last day a little more"
ends 95 80000; goes "$id" "$A" "$one" "the last twentieth stays for its windows"
ends 92 100000; goes "$id" "$A" "$one" "not yet the last day"
ends 82 300000; goes "$id" "$A" "$one" "its week is long"
ends 82 80000 "$two"; goes "$id" "$B" "$two" "its own job stays there"
ends 82 80000; x=$id; number "$B" 10; works 10 "$two"; goes "$x" "$A" "$one" "no room there"
ends 82 80000; plan "$A" 5 40 3600 70000; goes "$id" "$A" "$one" "its own week has more to lose"
ends 82 80000; echo share=own >> "$cloud/$id/job"; goes "$id" "$A" "$one" "one that may not move"
echo "ok: a week that ends soon is used first"

# How long a job takes is known from its like, not from what it was planned with.
heavy() { lib eval "weight $1; echo \$REPLY"; }
job a "$one" time=5400; x=$id; job b "$one" time=900; y=$id
[[ $(heavy "$x") == 2 && $(heavy "$y") == 1 ]] || fail "before anything is known: $(heavy "$x") $(heavy "$y")"
for n in 1 2 3 4 5 6 7 8 40 50; do echo "long-write $n"; echo "short-write 60"; echo "long-read 99"; done > "$cloud/.times"
[[ $(heavy "$x") == 1 && $(heavy "$y") == 4 ]] || fail "by their like: $(heavy "$x") $(heavy "$y")"
# From its first sign to its answer, however late somebody looks; after a handover from its first place on.
git init -q "$tmp/times"; echo "store=$tmp/times/.git" >> "$cloud/$x/job"
answered() { git -C "$tmp/times" -c user.name=t -c user.email=t@t update-ref "refs/fcc-cloud/$x" "$(GIT_AUTHOR_DATE="$1 +0000" GIT_COMMITTER_DATE="$1 +0000" git -C "$tmp/times" -c user.name=t -c user.email=t@t commit-tree -m x "$(git -C "$tmp/times" mktree < /dev/null)")"; }
printf 'is=s beat began=%s\n' "$now" > "$cloud/$x/beat"; answered $((now + 125)); clock 36000; lib took_time "$x"
[[ $(tail -n 1 "$cloud/.times") == "long-write 2" ]] || fail "it was not kept: $(tail -n 1 "$cloud/.times")"
printf 'started=%s\nround=2\nstarted=%s\n' "$((now - 36000))" "$((now - 33000))" >> "$cloud/$x/job"; answered $((now - 32940)); lib took_time "$x"
[[ $(tail -n 1 "$cloud/.times") == "long-write 51" ]] || fail "a job of two sessions: $(tail -n 1 "$cloud/.times")"
echo "ok: real durations"

# Two accounts learn apart.
fresh; works 12 "$one"; works 3 "$two"
places; [[ $(cat "$tmp/out") == "$A one: 12 work, Claude lets about 28 work at once, 0 wait for a place
$B redacted: 3 work, Claude lets about 28 work at once, 0 wait for a place" ]] || fail "a line for each account: $(cat "$tmp/out")"
job lost "$one" session=s; x=$id; job lost "$one" session=s; clock 241
for id in "$x" "$id"; do printf 'is=s  \nlooked=%s\n' "$now" > "$cloud/$id/beat"; done
places; knows "$A" 12 "two of one account did not begin"; [[ ! -e $cloud/.sessions-$B ]] || fail "the other account learned it too"
grep -q "^$A one: 12 work, 2 never began, .* about 12 .*nothing new before" "$tmp/out" && grep -q "^$B redacted: 3 work, Claude lets about 28 work at once, 0 wait for a place$" "$tmp/out" || fail "the pause of one: $(cat "$tmp/out")"
bash "$src/fcc-cloud" max > "$tmp/out"; [[ $(wc -l < "$tmp/out") == 2 ]] && grep -q "^$B redacted: 3 work.*; 3 of 500 cloud jobs run, the lower number counts$" "$tmp/out" || fail "max: $(cat "$tmp/out")"
FCC_CLOUD_SESSIONS=7 places; [[ $(grep -c 'at most 7 may' "$tmp/out") == 2 ]] || fail "fixed for each: $(cat "$tmp/out")"
fresh; works 2 "$one"; places; [[ $(cat "$tmp/out") == '2 work, Claude lets about 28 work at once, 0 wait for a place' ]] || fail "one account: $(cat "$tmp/out")"
echo "ok: two accounts learn apart, and have a line each"

# The one number from before goes once to the account of the newest job.
fresh; works 2 "$one"; clock 10; works 1 "$two"; printf 'sessions=19\nchanged=%s\nlowered=0\nwhy=\nfailed=\n' "$now" > "$cloud/.sessions"
places; knows "$B" 19 "the number from before"; grep -q "^$A .*about 28" "$tmp/out" && grep -q "^$B .*about 19" "$tmp/out" && [[ -e $cloud/.sessions ]] || fail "taken over: $(cat "$tmp/out")"
echo 'sessions=11' > "$cloud/.sessions"; clock 10; works 1 "$one"; places; knows "$B" 19 "taken over twice"; [[ ! -e $cloud/.sessions-$A ]] || fail "taken over by both"
fresh; works 1 "$two"; echo done > "$cloud/$id/state"; echo 'sessions=19' > "$cloud/.sessions"; places; knows "$B" 19 "from a job that is over"
# The account of old records is asked for once for each profile, not for each job, and then not at all.
fresh; works 40 "$one"; works 40 "$two"; : > "$tmp/pythons"; places; [[ $(wc -l < "$tmp/pythons") == 2 ]] || fail "asked $(wc -l < "$tmp/pythons") times who it is"
places; [[ $(wc -l < "$tmp/pythons") == 2 ]] || fail "asked again who it is"
echo "ok: the number from before, and records from before"

# Off: a job waits for its own account, and no job of another one waits for it.
fresh; number "$A" 10; works 10 "$one"; waits a "$one"; a=$id
stays "$a" "off"; share "$A"; stays "$a" "one alone is on"; waits b "$two"; goes "$id" "$B" "$two" "an account beside them"
# On: the next one goes to the account that has room, and once its own has room, there.
share "$A" "$B"; goes "$a" "$B" "$two" "the own one is full"; [[ $(last "$a" asked_config) == "$one" ]] || fail "not noted from where"
waits a "$one" share=own; stays "$id" "one that is kept on its account"; rm -r "${cloud:?}/$id"
waits a "$one" session=s session=; stays "$id" "one that had a session"; rm -r "${cloud:?}/$id"
waits a "$one"; number "$A" 20; goes "$id" "$A" "$one" "its own one first"
# A record from before, whose profile has gone over to an account that does not share: its job stays there.
fresh; number "$A" 10; works 10 "$one"; share "$A" "$C"; signed "$tmp/.claude-accounts/old" private-a; waits a "$tmp/.claude-accounts/old"; a=$id
places; signed "$tmp/.claude-accounts/old" private-b; stays "$a" "moved off an account that does not share"
[[ $(last "$a" account) == "$B" ]] || fail "the new account is not noted"; goes "$a" "$B" "$tmp/.claude-accounts/old" "then with its own"
rm -r "$tmp/.claude-accounts/old"
echo "ok: a full account passes its jobs on, only when the owner said so"

# Most room first; never to one that is full, paused, near the end of its plan, or where the repository is not trusted.
fresh; share "$A" "$B" "$C"; number "$A" 10; works 10 "$one"; number "$B" 20; number "$C" 15; waits a "$one"; a=$id
back() { lib drop_start "$a"; sed -i '/^queued_at=/,$d' "$cloud/$a/job"; touch "$cloud/$a/queued"; }
goes "$a" "$B" "$two" "most room"; back
plan "$B" 10 90; goes "$a" "$C" "$three" "the week is nearly used up"; back
plan "$B" 95.5 10; goes "$a" "$C" "$three" "the 5 hours are nearly used up"; back
plan "$B" 95 99 -10 -10; goes "$a" "$B" "$two" "a use from a time that is over"; back
plan "$B" 89 89; goes "$a" "$B" "$two" "under 90"; back
number "$B" 20 "$((now - 100))"; goes "$a" "$C" "$three" "paused"; back
number "$B" 20; signed "$two" private-b false; goes "$a" "$C" "$three" "no trust"; back
signed "$three" private-c false; stays "$a" "trusted nowhere"
mkdir -p "$tmp/.config/cue/runtime/more"; signed "$tmp/.config/cue/runtime/more/claude" private-c; goes "$a" "$C" "$tmp/.config/cue/runtime/more/claude" "another profile of that account"; back
rm "$tmp/.config/cue/runtime/more/claude/.credentials.json"; stays "$a" "signed out"
rm -r "$tmp/.config/cue/runtime/more"; signed "$two" private-b; signed "$three" private-c
echo "ok: the account with the most room, and only one that may"

# One that no account has room for is passed over, and keeps its turn.
fresh; number "$A" 10; works 10 "$one"; waits old "$one" queued_at=$((now - 9000)); old=$id; waits a "$one"; a=$id; waits b "$two"; b=$id
[[ $(lib next_job) == "$b" ]] || fail "it blocks the line: $(lib next_job)"
stays "$old" "it is full"; goes "$b" "$B" "$two" "passed over"
[[ $(lib next_job) == "$old" ]] || fail "the first one is not named when none has room"
number "$A" 15; [[ $(lib next_job) == "$old" ]] || fail "it lost its turn"; stays "$a" "before the older one"; goes "$old" "$A" "$one" "the oldest first"; goes "$a" "$A" "$one" "then the other"
# The window with the fewest running jobs comes first, whatever their accounts are.
fresh; works 1 "$one"; echo session=w1 > "$tmp/hand/.server/$id"; waits x "$two"; echo session=w1 > "$tmp/hand/.server/$id"; waits y "$one"; echo session=w2 > "$tmp/hand/.server/$id"
[[ $(lib next_job) == "$id" ]] || fail "windows do not share any more"
echo "ok: a job without a place does not block the others"

# Test machines: a new one by the same rule, and a shared one.
host() { i=$((i + 1)); id=$(printf '0101-%06d-host-%04x' "$i" "$i"); mkdir "$cloud/$id"; touch "$cloud/$id/up"  # CONFIG ACCOUNT
  printf 'kind=host\nurl=u\nstore=%s\nmodel=haiku\nconfig=%s\naccount=%s\nversion=%s\nstarted=%s\nidle=600\nlife=3000\nper=5\nsession=s\n' "$repo/.git" "$1" "$2" "$version" "$now" > "$cloud/$id/job"; }
version=$(lib eval 'declare -f host_script test_script | sha256sum | cut -c1-12')
machine() {  # → HOST NEW, as a test on the first account gets them
  rc=0; lib eval "declare -A load=() mem=(); machines=() store='$repo/.git' url=u account=$A config='$one' model=haiku per=5 avoid='' sha=s secs=60 idle=600 life=3000 beat=120; take_test 0 true" > "$tmp/out" 2> "$tmp/err" || rc=$?
  read -r _ h new < "$tmp/out" || h="" new=""
}
fresh; number "$A" 10; works 10 "$one"; host "$two" "$B"; x=$id
machine; [[ $rc == 75 ]] || fail "off: a machine of another account: $(cat "$tmp/out")"
[[ ! -s $cloud/$x/state ]] || fail "the machine of another account was closed for nothing"
share "$A" "$B"; machine; [[ $rc == 0 && $h == "$x" && $new == 0 ]] || fail "a shared machine: $rc $(cat "$tmp/out" "$tmp/err")"
echo lost > "$cloud/$x/state"; rm -r "$cloud"/*-test-*
FCC_CLOUD_ACCOUNT=own machine; [[ $rc == 75 ]] || fail "kept on its account: $(cat "$tmp/out")"
machine; [[ $rc == 0 && $new == 1 && $(last "$h" account) == "$B" && $(last "$h" config) == "$two" ]] || fail "a new machine: $rc $(cat "$tmp/err")"
rm -r "$cloud"/*-test-* "${cloud:?}/$h"; plan "$B" 10 95; machine; [[ $rc == 75 ]] || fail "a machine near the end of the plan"
number "$A" 20; machine; [[ $rc == 0 && $new == 1 && $(last "$h" account) == "$A" ]] || fail "its own one first: $rc $(cat "$tmp/err")"
# A new one opens where the week is nearly over, though there is room here; and here when that account is full.
fresh; share "$A" "$B"; plan "$A" 5 50 3600 475200; plan "$B" 5 82 3600 80000; machine
[[ $rc == 0 && $new == 1 && $(last "$h" account) == "$B" && $(last "$h" config) == "$two" ]] || fail "not where the week ends first: $rc $h $(cat "$tmp/err")"
fresh; share "$A" "$B"; plan "$A" 5 50 3600 475200; plan "$B" 5 82 3600 80000; number "$B" 10; works 10 "$two"; machine
[[ $rc == 0 && $new == 1 && $(last "$h" account) == "$A" && $(last "$h" config) == "$one" ]] || fail "it does not open here: $rc $h $(cat "$tmp/err")"
signed "$two" private-b false; fresh; share "$A" "$B"; number "$A" 10; works 10 "$one"; machine
[[ $rc == 75 ]] && ! compgen -G "$cloud/*-host-*" > /dev/null || fail "it opens on a full account by the figures of another: $rc $h"; signed "$two" private-b
echo "ok: test machines go by the same rule"

# Tests fill the fullest machine, whether jobs wait for a place or not, and a machine without a test makes room for a job.
busy() { i=$((i + 1)); mkdir "$cloud/$(printf '0101-%06d-test-%04x' "$i" "$i")"; printf 'kind=test\nhost=%s\nmem=900\ncaller=%s\nsince=%s\nstarted=%s\n' "$1" "$$" "$(lib since "$$")" "$now" > "$cloud/$(printf '0101-%06d-test-%04x' "$i" "$i")/job"; }   # HOST
fresh; number "$A" 20; host "$one" "$A"; x=$id; host "$one" "$A"; y=$id; for n in 1 2 3; do busy "$x"; done; busy "$y"; busy "$y"
machine; [[ $rc == 0 && $new == 0 && $h == "$x" ]] || fail "no job waits, and not the fullest: $rc $h $(cat "$tmp/err")"
rm -r "$cloud/$(cut -d' ' -f1 "$tmp/out")"; waits q "$one"
machine; [[ $rc == 0 && $new == 0 && $h == "$x" ]] || fail "a job waits, and not the fullest: $rc $h $(cat "$tmp/err")"
export FCC_CLOUD_YIELD=120
fresh; number "$A" 12; works 7 "$one"; for n in 1 2 3 4 5; do host "$one" "$A"; done; y=$id; busy "$y"; clock 119; waits q "$one"
! lib idle_machine "$id" > "$tmp/out" || fail "a machine went at once: $(cat "$tmp/out")"
clock 2; x=$(lib idle_machine "$id") && [[ $x != "$y" && $(cat "$cloud/$x/state") == lost ]] || fail "no idle machine gave way"
lib idle_machine "$id" > "$tmp/out" && fail "two for one place: $(cat "$tmp/out")"
goes "$id" "$A" "$one" "the place of an idle machine"
fresh; number "$A" 12; works 9 "$one"; for n in 1 2 3; do host "$one" "$A"; done; clock 300; waits q "$one"
! lib idle_machine "$id" > "$tmp/out" || fail "the last three are kept for tests: $(cat "$tmp/out")"
unset FCC_CLOUD_YIELD
echo "ok: tests make room for jobs that wait"

# The owner's switch. It shows no address, token or account id.
fresh; works 2 "$one"; plan "$A" 12 34
"$src/fcc-worker" cloud-accounts > "$tmp/out"
[[ $(cat "$tmp/out") == "$B redacted: the plan's use is not known, 0 at work, Claude lets about 28 work at once, does not share
$A one: 34 % of the week and 12 % of the 5 hours used, 2 at work, Claude lets about 28 work at once, does not share
$C third: the plan's use is not known, 0 at work, Claude lets about 28 work at once, does not share" ]] || fail "the list: $(cat "$tmp/out")"
"$src/fcc-worker" cloud-accounts on "$A" "$B" > "$tmp/out"; [[ $(grep -c ', shares$' "$tmp/out") == 2 && $(wc -l < "$cloud/.accounts") == 2 ]] || fail "on: $(cat "$tmp/out")"
bash "$src/fcc-cloud" accounts off "$B" > "$tmp/out"; [[ $(cat "$cloud/.accounts") == "$A" ]] && grep -q 'shares with nobody' "$tmp/out" || fail "off: $(cat "$tmp/out")"
for bad in "on 0123456789abcdef" "on x" on maybe; do ! bash "$src/fcc-cloud" accounts $bad > "$tmp/out" 2>&1 || fail "accounts $bad"; done   # several words
[[ $(cat "$cloud/.accounts") == "$A" ]] || fail "a wrong id was kept"
echo "ok: the switch"

# The whole way, with a fake claude that notes its profile.
fresh; rm "$tmp/clock" "$tmp/date"; now=$(date +%s)
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
echo "${CLAUDE_CONFIG_DIR:-none}" >> "$FAKE/profiles"
[[ ! -e $FAKE/refuse || $(< "$FAKE/refuse") != "${CLAUDE_CONFIG_DIR:-}" ]] || { echo "Error: $(cat "$FAKE/why")"; printf 'Ask your admin.\n\e[>4m\e[<u\e7 \e8\n'; exit 1; }  # claude ends with codes for the terminal
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
git init -q --bare "$tmp/hub.git"; git init -q "$repo"; cd "$repo"; echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
start() { printf '%s | write,time=900 | @task.md\n' "$1" > "$tmp/row"; echo "look at it" > "$tmp/task.md"; CLAUDE_CONFIG_DIR=$one bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err" || fail "start: $(cat "$tmp/err")"; }
number "$A" 10; works 10 "$one"; share "$A" "$B"
a=$(start other); [[ $(cat "$tmp/profiles") == "$two" && -n $(last "$a" session) && $(last "$a" account) == "$B" ]] || fail "it did not start with the other account: $(cat "$cloud/$a/job")"
a=$(FCC_CLOUD_ACCOUNT=own start mine); [[ -e $cloud/$a/queued && $(wc -l < "$tmp/profiles") == 1 && $(last "$a" account) == "$A" ]] || fail "it does not keep its account: $(cat "$cloud/$a/job")"
bash "$src/fcc-cloud" stop "$a" > /dev/null 2>&1 || true; [[ -s $cloud/$a/state ]] || fail "stop"
# What the other account does not start comes back, with its age in the line, and is not lost.
echo "getaddrinfo ENOTFOUND api.anthropic.com" > "$tmp/why"; echo "$two" > "$tmp/refuse"; a=$(start down); [[ -e $cloud/$a/queued && $(last "$a" share) == own && ! -e $cloud/.refused-$B ]] || fail "a line that was down counts as a no"
bash "$src/fcc-cloud" stop "$a" > /dev/null 2>&1 || true
# But one that may have a session there is not started a second time at home.
echo "socket hang up" > "$tmp/why"; n=$(wc -l < "$tmp/profiles"); printf 'unsure | write,time=900 | @task.md\n' > "$tmp/row"; rc=0; CLAUDE_CONFIG_DIR=$one bash "$src/fcc-cloud" swarm -f "$tmp/row" > "$tmp/out" 2> "$tmp/err" || rc=$?
[[ $rc == 1 && $(wc -l < "$tmp/profiles") == $((n + 1)) ]] && grep -q 'there may be a session, so it is not started again): Ask your admin.$' "$tmp/err" && grep -q 'nobody knows whether a cloud session was started' "$tmp/err" && [[ $(cat "$cloud"/*unsure*/state) == failed ]] && rm -rf "$cloud"/*unsure* || fail "one that may have a session: $rc $(cat "$tmp/err")"
sed -i '$d' "$tmp/profiles"
echo "not connected sk-ant-0123456789abcdefghijklmnop" > "$tmp/why"; a=$(start back); [[ -e $cloud/$a/queued && ! -s $cloud/$a/state && $(last "$a" config) == "$one" && $(last "$a" account) == "$A" && $(last "$a" share) == own && -n $(last "$a" queued_at) ]] || fail "a refused one: $(cat "$cloud/$a/job")"
grep -q 'waits for its own account' "$tmp/err" || fail "it does not say so: $(cat "$tmp/err")"
bash "$src/fcc-cloud" accounts > "$tmp/out"; grep -q '^  it refused a job 0 min ago .*: Error: not connected redacted$' "$tmp/out" || fail "the reason is not shown: $(cat "$tmp/out")"
b=$(start again); [[ -e $cloud/$b/queued && $(grep -cFx "$two" "$tmp/profiles") == 3 ]] || fail "asked again at once: $(cat "$tmp/profiles")"
bash "$src/fcc-cloud" stop "$b" > /dev/null 2>&1 || true
number "$A" 20; soon '[[ -n $(last "$a" session) ]]' || fail "it never started: $(cat "$cloud/$a/job")"; [[ $(tail -n 1 "$tmp/profiles") == "$one" ]] || fail "not with its own account"
echo "ok: a job starts with the other account, and comes back when that refuses it"
# The same for a test: its own account is asked then, which is full, so its caller comes again.
bash "$src/fcc-cloud" accounts on "$B" > "$tmp/out"; ! grep -q refused "$tmp/out" || fail "on does not end the hour"
number "$A" 10; : > "$tmp/profiles"; rc=0; CLAUDE_CONFIG_DIR=$one bash "$src/fcc-cloud" test true > "$tmp/out" 2> "$tmp/err" || rc=$?
[[ $rc == 75 && $(cat "$tmp/profiles") == "$two" ]] && grep -q 'no place now' "$tmp/err" && ! compgen -G "$cloud/*-host-*" > /dev/null || fail "a refused machine: $rc $(cat "$tmp/err" "$tmp/profiles")"
[[ -s $cloud/.refused-$B ]] || fail "the no to a test machine is not noted"
echo "ok: a test machine that the other account refuses"
