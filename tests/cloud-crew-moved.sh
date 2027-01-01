#!/usr/bin/env bash
# Jobs that move together to another Claude account share a machine there, and come back together when it does not start them. Claude is a
# fake and GitHub a local repository: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp"/*/.cloud/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_BEGIN FCC_CLOUD_STUCK FCC_CLOUD_STARTS FCC_CLOUD_END FCC_CLOUD_RESTART FCC_CLOUD_HELPER FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_CREW FCC_CLOUD_DAY
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en TZ=UTC
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_REUSE=0 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_SESSIONS FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cloud=$tmp/hand/.cloud now=1800000000
repo=$tmp/repo

signed() {  # FOLDER UUID: signed in to an account whose owner trusts the repository
  mkdir -p "$1"; echo private-token > "$1/.credentials.json"
  printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"%s","organizationUuid":"o"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$2" "$repo" > "$1/.claude.json"
}
of() { printf '%so' "$1" | sha256sum | cut -c1-16; }
one=$tmp/.claude-accounts/one two=$tmp/.claude-accounts/two three=$tmp/.claude-accounts/three
A=$(of private-a) B=$(of private-b) C=$(of private-c)
signed "$one" private-a; signed "$two" private-b; signed "$three" private-c

# The functions themselves, records made by hand and a clock that stands still, as in cloud-accounts.sh.
sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
real=$(command -v date)
cat > "$tmp/date" <<STUB
#!/usr/bin/env bash
[[ "\$*" != +%s || ! -s $tmp/clock ]] || exec cat "$tmp/clock"
exec "$real" "\$@"
STUB
chmod +x "$tmp/date"
clock() { now=$((now + $1)); echo "$now" > "$tmp/clock"; }
lib() { bash -c 'set -u; . "$1"; shift; "$@"' "$src/fcc-cloud" "$tmp/lib.sh" "$@"; }
fresh() { rm -rf "$tmp/hand"; mkdir -p "$cloud/.plan" "$tmp/hand/.server"; echo 500 > "$cloud/.max"; i=0; clock 100000; printf '%s\n' "$A" "$B" "$C" > "$cloud/.accounts"; }
job() {  # NAME CONFIG [LINE...] → id; started now
  i=$((i + 1)); id=$(printf '0101-%06d-%s-%04x' "$i" "$1" "$i"); mkdir "$cloud/$id"; echo x > "$cloud/$id/brief"
  { printf 'name=%s\nurl=hub\nmodel=sonnet\naccess=write\ntime=900\nlean=1\nstore=%s/.git\nconfig=%s\nstarted=%s\n' "$1" "$repo" "$2" "$now"; [[ $# -lt 3 ]] || printf '%s\n' "${@:3}"; } > "$cloud/$id/job"
}
waits() { job "$@"; touch "$cloud/$id/queued"; }
works() { local n; for n in $(seq "$1"); do job "w$n" "$2" session=s; printf 'is=s beat \nlooked=%s\n' "$now" > "$cloud/$id/beat"; done; }   # HOW-MANY CONFIG
number() { printf 'sessions=%s\nchanged=%s\nlowered=0\nwhy=\nfailed=\n' "$2" "$((now + 1))" > "$cloud/.sessions-$1"; }   # ACCOUNT N
plan() { echo "5 $((now + 3600)) $2 $((now + $3))" > "$cloud/.plan/$1"; }   # ACCOUNT WEEK SECONDS-LEFT
last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
record() { tail -n 15 "$cloud/$1/job"; }
riding() { wc -w <<< "$(last "$1" mates)"; }
along() {  # FIRST ID WHAT: it moved with the first to B, and its record says where it came from
  [[ $(last "$2" crew) == "$1" && " $1 $(last "$1" mates) " == *" $2 "* && ! -e $cloud/$2/queued ]] || fail "$3: it does not ride along: $(record "$2")"
  [[ $(last "$2" config) == "$two" && $(last "$2" account) == "$B" && $(last "$2" share) == moved && $(last "$2" queued_at) =~ ^[0-9]+$ ]] || fail "$3: not there: $(record "$2")"
}
waiting() { [[ -e $cloud/$1/queued && -z $(last "$1" crew) && -z $(last "$1" asked_account) ]] || fail "$2: it does not wait: $(record "$1")"; }   # ID WHAT
home() {  # ID CONFIG ACCOUNT SHARE WHAT: in the line of its own account again, with its age
  [[ -e $cloud/$1/queued && ! -s $cloud/$1/state && -z $(last "$1" crew) && -z $(last "$1" session) ]] || fail "$5: it does not wait: $(record "$1")"
  [[ $(last "$1" config) == "$2" && $(last "$1" account) == "$3" && $(last "$1" share) == "$4" ]] || fail "$5: not at home: $(record "$1")"
  [[ $(last "$1" queued_at) == "$(sed -n 's/^started=//p' "$cloud/$1/job" | head -n 1)" ]] || fail "$5: it lost its age: $(record "$1")"
}
moved() { lib take "$1" && [[ $(last "$1" account) == "$B" && $(last "$1" share) == moved ]] || fail "$2: the first does not move: $(record "$1")"; }   # ID WHAT
goes() { moved "$1" "$2"; clock 5; lib crew "$1" || fail "$2: crew"; }   # ID WHAT
full() { fresh; number "$A" 2; works 2 "$one"; number "$C" 1; works 1 "$three"; number "$B" 12; works "${1:-8}" "$two"; }   # no place at A and C, one at B: three of its twelve are kept for tests

# Three that move together are one session there, in the records and in the count.
full; waits a "$one"; a=$id; waits b "$one"; b=$id; waits c "$one"; c=$id; clock 10
goes "$a" "three"; along "$a" "$b" "three"; along "$a" "$c" "three"
[[ $(last "$b" asked_config) == "$one" && $(last "$b" asked_account) == "$A" && $(last "$b" queued_at) == "$((now - 15))" ]] || fail "what it was asked with: $(record "$b")"
[[ $(lib eval "survey; echo \${N[$B jobs]} \${N[$B along]} \${N[$A jobs]}") == "9 2 2" ]] || fail "the count: $(lib eval "survey; declare -p N")"
# A place there for each: none shares. Places for some: only the rest is packed together.
full 6; waits a "$one"; a=$id; waits b "$one"; waits c "$one"; goes "$a" "room"; [[ $(riding "$a") == 0 ]] || fail "they share though each has a place: $(record "$a")"
full 7; waits a "$one"; a=$id; for n in 1 2; do waits "r$n" "$one"; done; goes "$a" "two places"; [[ $(riding "$a") == 1 ]] || fail "three for two places: $(last "$a" mates)"
# The same with a place at the third account: now there is one for each.
full 7; number "$C" 2; waits a "$one"; a=$id; for n in 1 2; do waits "r$n" "$one"; done; goes "$a" "a third account"; [[ $(riding "$a") == 0 ]] || fail "the place of the third account does not count: $(last "$a" mates)"
echo "ok: three that move together share a machine"

# What may not move stays, and so does what does not fit to the first.
full; waits a "$one"; a=$id; stay=()
waits own "$one" share=own; stay+=("$id"); waits model "$one" model=opus; stay+=("$id"); waits read "$one" access=read priority=low; stay+=("$id")
waits url "$one" url=other; stay+=("$id"); waits repo "$one" "store=$tmp/other/.git"; stay+=("$id"); waits solo "$one" solo=1; stay+=("$id")
waits had "$one" session=old session=; stay+=("$id"); waits fits "$one"; b=$id
goes "$a" "what stays"; along "$a" "$b" "what fits"; for id in "${stay[@]}"; do waiting "$id" "what stays"; done
[[ $(last "$a" mates) == "$b" ]] || fail "others ride along: $(last "$a" mates)"
# A job of that account itself rides with them, and one of a third account comes back to that one.
full; waits a "$one"; a=$id; clock 1; waits there "$two"; b=$id; waits third "$three"; c=$id; goes "$a" "three accounts"
along "$a" "$c" "the third account"; [[ $(last "$b" crew) == "$a" && -z $(last "$b" share) ]] || fail "its own one: $(record "$b")"
lib alone "$a"; home "$c" "$three" "$C" "" "back to the third"; [[ -e $cloud/$b/queued && $(last "$b" account)$(last "$b" config) == "$two" ]] || fail "its own one: $(record "$b")"
# A profile that another account has signed in to since: its job stays for take to look at.
full; waits a "$one"; a=$id; waits b "$three" "account=$C"; b=$id; signed "$three" private-x; goes "$a" "another login"; waiting "$b" "another login"; signed "$three" private-c
# What may wait does not go where the week is used too fast.
full; waits a "$one"; a=$id; waits low "$one" priority=low; b=$id; plan "$B" 70 475200; goes "$a" "haste"; waiting "$b" "haste"
echo "ok: what may not move stays"

# The week of B ends soon: they go there though A has places, as many as its plan still bears.
ends() { fresh; number "$A" 20; number "$B" 12; works 8 "$two"; plan "$A" 50 475200; plan "$B" "$1" 80000; waits a "$one"; a=$id; ids=(); for n in 1 2 3 4 5; do waits "r$n" "$one"; ids+=("$id"); done; }   # WEEK
ends 60; goes "$a" "the last day"; [[ $(riding "$a") == 5 ]] || fail "the last day: $(last "$a" mates)"
ends 82; goes "$a" "nearly used up"; [[ $(riding "$a") == 2 ]] || fail "nearly used up: $(last "$a" mates)"
ends 82; moved "$a" "used up since"; plan "$B" 95 80000; lib crew "$a"; for id in "${ids[@]}"; do waiting "$id" "used up since it was taken"; done
ends 82; moved "$a" "a no since"; echo "$now no" > "$cloud/.refused-$B"; lib crew "$a"; for id in "${ids[@]}"; do waiting "$id" "it has refused since"; done
ends 60; echo 1 > "$cloud/.crew"; goes "$a" "crew off"; [[ -z $(last "$a" mates)$(last "$a" crew) ]] || fail "crew off: $(record "$a")"; for id in "${ids[@]}"; do waiting "$id" "crew off"; done
echo "ok: the last day, a plan nearly used up, and crew off"

# Killed in the middle of a move: it still stands in the line, with the other account in its record. It goes home before it is taken.
full; waits a "$one"; a=$id; waits b "$one"; b=$id; moved "$a" "cut off"
lib eval "rm() { kill -9 \$BASHPID; }; crew $a" 2> /dev/null || true
[[ -e $cloud/$b/queued && $(last "$b" share) == moved && $(riding "$a") == 0 ]] || fail "not killed there: $(record "$b")"
number "$A" 3; number "$B" 11; lib take "$b" || lib take "$b" || fail "it is stuck: $(record "$b")"
[[ $(last "$b" account) == "$A" && $(last "$b" config) == "$one" && -z $(last "$b" share)$(last "$b" crew) ]] || fail "it does not go home: $(record "$b")"
# One that is under way belongs to its caller: a second take leaves it alone.
full; waits a "$one"; a=$id; moved "$a" "twice"; ! lib take "$a" || fail "taken twice"; [[ $(last "$a" account) == "$B" && $(last "$a" share) == moved ]] || fail "sent home while it starts: $(record "$a")"
echo "ok: a move that was cut off"

# The whole way, with a fake claude that notes its profile, and a GitHub that refuses a branch.
rm "$tmp/clock" "$tmp/date"
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
echo "$CLAUDE_CONFIG_DIR" >> "$FAKE/profiles"
[[ ! -e $FAKE/refuse || $(< "$FAKE/refuse") != "$CLAUDE_CONFIG_DIR" ]] || { echo "Error: $(cat "$FAKE/why")"; exit "$(cat "$FAKE/code")"; }
echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
cat > "$tmp/update" <<STUB
#!/bin/sh
[ ! -s "$tmp/barred" ] || [ "\$1" != "refs/heads/fcc-cloud/\$(cat "$tmp/barred")-start" ]
STUB
chmod +x "$tmp/claude" "$tmp/update"
git init -q --bare "$tmp/hub.git"; cp "$tmp/update" "$tmp/hub.git/hooks/update"; git init -q "$repo"; cd "$repo"; echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
quiet() { pkill -f "$src/fcc-cloud _pump" || true; sleep .3; }
start() { printf '%s | write,time=900 | @task.md\n' "$1" > "$tmp/row"; echo "look at it" > "$tmp/task.md"; id=$(CLAUDE_CONFIG_DIR=$one bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err") || fail "start: $(cat "$tmp/err")"; }
trio() {  # three that wait, then a place for one at B
  quiet; fresh; rm -f "$tmp/clock" "$tmp/refuse" "$tmp/barred"; now=$(date +%s); : > "$tmp/profiles"; number "$A" 2; works 2 "$one"; number "$C" 1; works 1 "$three"; number "$B" 11; works 9 "$two"
  start a; a=$id; start b; b=$id; start c; c=$id; quiet; for id in "$a" "$b" "$c"; do [[ -e $cloud/$id/queued ]] || fail "it does not wait: $(record "$id")"; done
  number "$B" 13
}
asked() { [[ $(cat "$tmp/profiles") == "$1" ]] || fail "$2: claude was asked with $(cat "$tmp/profiles")"; }   # PROFILES WHAT
leader() { first=""; for id in "$a" "$b" "$c"; do ! grep -q '^mates=.' "$cloud/$id/job" || first=$id; done; [[ -n $first ]] || fail "no crew: $(record "$a")"; }   # → first
trio; lib start_some || true; leader; s=$(last "$first" session)
for id in "$a" "$b" "$c"; do along "$first" "$id" "started"; [[ -n $s && $(last "$id" session) == "$s" ]] || fail "not one session: $(record "$id")"; done; asked "$two" "one session"

refusal() {  # CODE WHY SHARE-OF-THE-FIRST WHAT
  local share
  trio; echo "$two" > "$tmp/refuse"; echo "$1" > "$tmp/code"; echo "$2" > "$tmp/why"; lib start_some || true; leader
  for id in "$a" "$b" "$c"; do
    [[ $(last "$id" asked_account) == "$A" ]] || fail "$4: it did not move: $(record "$id")"
    share=""; [[ $id != "$first" ]] || share=$3
    home "$id" "$one" "$A" "$share" "$4"
    ! git -C "$tmp/hub.git" rev-parse -q --verify "refs/heads/fcc-cloud/$id-start" > /dev/null || fail "$4: its start branch stays"
  done
  asked "$two" "$4"
}
refusal 1 "not connected" own "a refused start"
[[ $(echo "$cloud"/.refused-*) == "$cloud/.refused-$B" ]] && grep -q 'not connected' "$cloud/.refused-$B" || fail "the no is not noted"
lib start_some || true; asked "$two" "asked again at once"
number "$A" 3; lib start_some || true; asked "$two"$'\n'"$one" "at home"; for id in "$a" "$b" "$c"; do [[ -n $(last "$id" session) && $(last "$id" account) == "$A" ]] || fail "it did not start at home: $(record "$id")"; done
refusal 75 "no memory" "" "no memory for the start"; [[ ! -e $cloud/.refused-$B ]] || fail "no memory counts as a no"
# The no stands before one of them is in the line again: else it is sent there once more.
trio; echo "$two" > "$tmp/refuse"; echo 1 > "$tmp/code"; echo no > "$tmp/why"
lib eval "touch() { [[ -s \$ROOT/.refused-$B ]] || echo early >> $tmp/early; command touch \"\$@\"; }; start_some" || true; leader; [[ ! -e $tmp/early ]] || fail "in the line before the no is noted"
echo "ok: a refused start brings all of them back"

# A line that broke on the way: there may be a session, and it has the tasks of all three. None is started again, each has the reason.
trio; echo "$two" > "$tmp/refuse"; echo 1 > "$tmp/code"; echo "socket hang up" > "$tmp/why"; lib start_some || true; leader; number "$A" 9; lib start_some || true; asked "$two" "it may have a session"
bash "$src/fcc-cloud" status > /dev/null 2>&1 || true
for id in "$a" "$b" "$c"; do
  [[ $(cat "$cloud/$id/state") == failed && ! -e $cloud/$id/queued ]] && grep -q 'never started: claude broke (exit code 1).*there may be a session.*socket hang up' "$cloud/$id/why" || fail "it may have a session: $(record "$id")"
done
echo "ok: a crew that may have a session is not started again"

# A mate whose start cannot be made goes home, the others start.
trio; x=$(lib next_job); for id in "$a" "$b" "$c"; do [[ $id == "$x" ]] || y=$id; done; echo "$y" > "$tmp/barred"
lib eval "start_some() { take $x && crew $x && launch $x; }; start_some" || fail "the others do not start: $(cat "$cloud/$x/start.log")"
home "$y" "$one" "$A" "" "a mate that cannot start"; [[ $(last "$y" solo) == 1 && $(riding "$x") == 1 ]] || fail "it does not stand aside: $(record "$y")"
for id in "$a" "$b" "$c"; do [[ $id == "$y" ]] || { along "$x" "$id" "the others"; [[ -n $(last "$id" session) ]] || fail "the others do not start: $(record "$id")"; }; done; asked "$two" "the others"
echo "ok: a mate that cannot start"

# Killed after a mate was noted and before the first knew of it, or while they come back: each is found by its silence and goes home.
found() {  # WHAT
  local still=()
  number "$B" 11; number "$A" 6; : > "$tmp/profiles"; echo 1 > "$cloud/.crew"
  for id in "$a" "$b" "$c"; do [[ -e $cloud/$id/queued ]] || { still+=("$id"); echo "started=$((now - 2000))" >> "$cloud/$id/job"; }; done
  lib look_around "${still[@]}"   # silence is what lies between two looks
  for id in "${still[@]}"; do sed -i "s/^looked=.*/looked=$((now - 1900))/" "$cloud/$id/beat"; done; bash "$src/fcc-cloud" status > /dev/null 2>&1
  soon '[[ -n $(last "$a" session) && -n $(last "$b" session) && -n $(last "$c" session) ]]' || fail "$1: one is lost: $(record "$a"; record "$b"; record "$c")"
  sleep 1.5; quiet
  for id in "$a" "$b" "$c"; do [[ $(last "$id" account) == "$A" && $(grep -c '^session=.' "$cloud/$id/job") == 1 ]] || fail "$1: $(record "$id")"; done
  asked "$one"$'\n'"$one"$'\n'"$one" "$1"
}
trio; x=$(lib next_job); moved "$x" "killed"; lib eval "rm() { command rm \"\$@\"; kill -9 \$BASHPID; }; crew $x" 2> /dev/null || true
[[ $(riding "$x") == 0 && $(grep -lx "crew=$x" "$cloud"/*/job | wc -l) == 1 ]] || fail "not killed there"; found "before the first knew"
trio; echo "$two" > "$tmp/refuse"; echo 1 > "$tmp/code"; echo no > "$tmp/why"; x=$(lib next_job); goes "$x" "killed"; rm -f "$tmp/clock"
lib eval "touch() { command touch \"\$@\"; kill -9 \$BASHPID; }; launch $x" > /dev/null 2>&1 || true
n=0; for id in "$a" "$b" "$c"; do [[ ! -e $cloud/$id/queued ]] || n=$((n + 1)); done; [[ $n == 1 && ! -e $cloud/$x/queued ]] || fail "not killed there: $n in the line"; found "while they come back"
echo "ok: nothing is lost or started twice when the program is killed"
