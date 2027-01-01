#!/usr/bin/env bash
# The night line: a job with `PRIORITY: night` waits until the owner's working day is over, and holds up nobody. Claude is a fake and
# GitHub a local repository: no network, no model. The clock stands still, and the hours are those of UTC.
set -euo pipefail
export FCC_CLOUD_CREW=1 TZ=UTC
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp"/*/.cloud/*/queued; pkill -f "$src/fcc-cloud _pump" || true; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_DAY FCC_CLOUD_HELPER FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_HERE_AFTER
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FCC_CLOUD_REUSE=0 FAKE=$tmp
export FCC_CLOUD_BEGIN=0 FCC_CLOUD_STUCK=0 FCC_CLOUD_RESTART=0
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_SESSIONS FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .1; done; return 1; }
cloud=$tmp/hand/.cloud repo=$tmp/repo
day=$((1800000000 - 1800000000 % 86400))   # a midnight

signed() {  # FOLDER UUID
  mkdir -p "$1"; echo private-token > "$1/.credentials.json"
  printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"%s","organizationUuid":"o"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$2" "$repo" > "$1/.claude.json"
}
of() { printf '%so' "$1" | sha256sum | cut -c1-16; }
one=$tmp/.claude-accounts/one two=$tmp/.claude-accounts/two
A=$(of private-a) B=$(of private-b)
signed "$one" private-a; signed "$two" private-b

sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
real=$(command -v date)
cat > "$tmp/date" <<STUB
#!/usr/bin/env bash
[[ "\$*" != +%s || ! -s $tmp/clock ]] || exec cat "$tmp/clock"
exec "$real" "\$@"
STUB
chmod +x "$tmp/date"
at() { now=$((day + $1 * 3600 + ${2:-0} * 60)); echo "$now" > "$tmp/clock"; }   # HOUR [MINUTE]; 24 and more: the next day
lib() { bash -c 'set -u; . "$1"; shift; "$@"' "$src/fcc-cloud" "$tmp/lib.sh" "$@"; }
fresh() { pkill -f "$src/fcc-cloud _pump" || true; rm -rf "$tmp/hand"; mkdir -p "$cloud/.plan" "$tmp/hand/.server"; echo 500 > "$cloud/.max"; i=0; }
job() {  # NAME CONFIG [LINE...] → id; started now
  i=$((i + 1)); id=$(printf '0101-%06d-%s-%04x' "$i" "$1" "$i"); mkdir "$cloud/$id"
  { printf 'name=%s\naccess=write\nlean=1\nstore=%s/.git\ntree=%s\nconfig=%s\nstarted=%s\n' "$1" "$repo" "$repo" "$2" "$now"; [[ $# -lt 3 ]] || printf '%s\n' "${@:3}"; } > "$cloud/$id/job"
}
waits() { job "$@"; touch "$cloud/$id/queued"; }
night() { waits "$1" "$2" priority=night window="$1" "${@:3}"; }
works() { local n; for n in $(seq "$1"); do job "w$n" "$2" session=s; printf 'is=s beat \nlooked=%s\n' "$now" > "$cloud/$id/beat"; done; }
number() { printf 'sessions=%s\nchanged=%s\nlowered=0\nwhy=\nfailed=\n' "$2" "$((now + 1))" > "$cloud/.sessions-$1"; }
plan() { echo "5 $((now + 3600)) $2 $3" > "$cloud/.plan/$1"; }   # ACCOUNT WEEK UNTIL
share() { printf '%s\n' "$@" > "$cloud/.accounts"; }
last() { sed -n "s/^$2=//p" "$cloud/$1/job" | tail -n 1; }
next() { lib next_job || true; }
is_next() { local got; got=$(next); [[ $got == "$1" ]] || fail "$2: next is '$got', not '$1'"; }
held() { lib held_jobs | tr '\n' ' '; }
goes() {  # ID ACCOUNT CONFIG WHAT
  lib take "$1" || fail "$4: no place"
  [[ $(last "$1" config) == "$3" && $(last "$1" account) == "$2" && ! -e $cloud/$1/queued ]] || fail "$4: $(cat "$cloud/$1/job")"
}

# By day it waits, and holds up nobody.
fresh; at 21; night n "$one"; n=$id; night r "$one" access=read; r=$id; waits plain "$one" window=p; p=$id; waits low "$one" priority=low window=l; l=$id; waits high "$two" priority=high window=h; h=$id
is_next "$h" "the urgent one"; goes "$h" "$(of private-b)" "$two" "high"; is_next "$p" "a normal one"; goes "$p" "$A" "$one" "normal"
is_next "$l" "a low one"; goes "$l" "$A" "$one" "low"; is_next "" "nothing else by day"
! lib take "$n" || fail "it started by day"; [[ $(held) == "$n $r " ]] || fail "nobody waits for the night: $(held)"
[[ $(stat -c %Y "$cloud/$n/held") == "$now" ]] || fail "the mark does not go by the clock of the loop"
lib cmd__places > "$tmp/out" 2>&1; grep -q ', 2 wait for the night, from 22:00' "$tmp/out" && ! grep -q 'low priority' "$tmp/out" || fail "the places: $(cat "$tmp/out")"
sed -i "s/^started=.*/started=$((now - 50000))/" "$cloud/$n/job"; [[ $(lib refresh "$n") == queued ]] || fail "12 hours in the line ended it"
# Both kinds of waiting are told apart.
plan "$A" 50 $((now + 475200)); waits slow "$one" priority=low; lib cmd__places > "$tmp/out" 2>&1
grep -q '1 with low priority wait until the plan has room again, 2 wait for the night' "$tmp/out" || fail "both: $(cat "$tmp/out")"
echo "ok: by day a night job waits, and the others go"

# The day is over: it runs, after all others, whatever it waited by day. The plan used too fast does not hold it.
fresh; at 9; night old "$one" queued_at=$((now - 99999)); n=$id; is_next "" "9:00"
at 21 59; is_next "" "21:59"
at 22; waits plain "$one" window=p; p=$id; waits review "$one" access=read window=v; v=$id
is_next "$v" "a review first"; rm "$cloud/$v/queued"; is_next "$p" "then the normal one, though newer"; rm "$cloud/$p/queued"; is_next "$n" "at last the night job"
[[ -z $(held | grep -v "$n" || true) ]] || fail "held: $(held)"
plan "$A" 60 $((now + 475200)); waits slow "$one" priority=low; is_next "$n" "haste holds low ones, not night ones, outside the day"
echo "ok: at 22:00 it goes, behind the others"
at 27; is_next "$n" "3:00"; goes "$n" "$A" "$one" "3:00"
fresh; at 32; night n "$one"; is_next "" "8:00, the next working day"; [[ $(held) == "$id " ]] || fail "8:00: $(held)"
at 31 59; is_next "$id" "7:59"
fresh; at 21; night n "$one"; FCC_CLOUD_DAY=9-20 lib next_job > "$tmp/out" || true; [[ $(cat "$tmp/out") == "$id" ]] || fail "other working hours"
echo "ok: 3:00, 8:00 and other working hours"

# Outside the day it goes to the account whose week ends first, as others do.
fresh; at 22; share "$A" "$B"; plan "$A" 50 $((now + 475200)); plan "$B" 82 $((now + 80000)); night n "$one"
goes "$id" "$B" "$two" "the week that ends first"

# A week that ends before the working day does: what is left of it would be lost, so it starts at once, and only there.
fresh; at 21; plan "$A" 40 $((day + 21 * 3600 + 1800)); night n "$one"; is_next "$id" "its week ends at 21:30"; goes "$id" "$A" "$one" "its own week"
plan "$A" 40 $((day + 23 * 3600)); night m "$one"; is_next "" "its week ends in the night: there is time after 22:00"
plan "$A" 100 $((day + 21 * 3600 + 1800)); is_next "" "nothing is left of the week"
plan "$A" 40 $((day + 45 * 3600)); is_next "" "its week ends tomorrow"
fresh; at 8; plan "$A" 40 $((day + 20 * 3600)); night n "$one"; is_next "$id" "8:00 on the day its week ends"
fresh; at 21; share "$A" "$B"; plan "$A" 40 $((day + 22 * 3600)); plan "$B" 40 $((now + 475200))
night moves "$two"; n=$id; night stays "$two" share=own; s=$id; goes "$n" "$A" "$one" "to the account whose week ends today"
is_next "" "one that may not move does not take that of another"; [[ $(held) == "$s " ]] || fail "not held: $(held)"
fresh; at 21; share "$A" "$B"; plan "$A" 40 $((day + 22 * 3600)); plan "$B" 40 $((now + 475200)); number "$A" 10; works 10 "$one"; night n "$one"; n=$id
! lib take "$n" || fail "with no room there it went to an account that loses nothing: $(cat "$cloud/$n/job")"
# Nor does it ride along with a job on an account that loses nothing.
echo x > "$cloud/$n/brief"; waits lead "$two" share=own time=900; lead=$id; echo x > "$cloud/$lead/brief"; number "$B" 5; works 3 "$two"
lib take "$lead" || fail "the leader"; FCC_CLOUD_CREW=8 lib crew "$lead"; [[ -e $cloud/$n/queued && -z $(last "$lead" mates) ]] || fail "it rode along: $(cat "$cloud/$lead/job")"
echo "ok: a week that ends today is used, and only on its account"

# This computer is the owner's by day.
git init -q "$repo"   # the local takeover looks at it
fresh; at 21; night n "$one" may=1 model=sonnet queued_at=$((now - 9999)); echo look > "$cloud/$id/task"
! lib may_move "$id" || fail "it moved here by day"; at 22; lib may_move "$id" || fail "it does not move here at night"
echo "ok: not on this computer by day"

# The list: what waits, and what the last night did.
fresh; at 32; night waiting "$one" queued_at=$((day + 21 * 3600))
ended() { job "$1" "$one" priority="${3:-night}"; echo "$2" > "$cloud/$id/state"; touch -d "@$((day + $4 * 3600))" "$cloud/$id/state"; }   # NAME STATE PRIORITY HOUR
ended good done night 23; ended bad failed night 27; ended gone lost night 30; ended before done night 21; ended day done normal 23
"$src/fcc-worker" night > "$tmp/out" 2> "$tmp/err" || fail "night: $(cat "$tmp/out" "$tmp/err")"
want="waiting for the night: 1 (they may start from 22:00)
  waiting  $repo  since Jan 14 21:00
the last night, since Jan 14 22:00:
  done: 1 (good)
  failed: 1 (bad)
  lost: 1 (gone)"
[[ $(cat "$tmp/out") == "${want//Jan 14/$($real -d "@$day" '+%b %d')}" ]] || fail "the list: $(cat "$tmp/out")"
FCC_LANG=hu "$src/fcc-worker" night > "$tmp/out" 2>&1; grep -q 'éjszakára vár: 1' "$tmp/out" && grep -q 'kész: 1 (good)' "$tmp/out" || fail "in Hungarian: $(cat "$tmp/out")"
echo "ok: fcc-worker night"

# The whole way: the line in the task and the option of the row, and the loop starts it when the day is over.
fresh; rm "$tmp/clock"; at 21
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
echo x >> "$FAKE/starts"; echo "View: https://claude.ai/code/session_01Fake$RANDOM$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"; export CLAUDE_CONFIG_DIR=$one
git init -q --bare "$tmp/hub.git"; git init -q "$repo"; cd "$repo"; echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
printf 'later | write,time=900 | @task.md\n' > "$tmp/row"; printf 'look at it\nPRIORITY: night\n' > "$tmp/task.md"
a=$(bash "$src/fcc-cloud" swarm -f "$tmp/row" 2> "$tmp/err") || fail "start: $(cat "$tmp/err")"
printf 'cloud | row | %s | write,priority=night | look\ncloud | now | %s | write | look\n' "$repo" "$repo" > "$tmp/rows"
"$src/fcc-worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 || fail "swarm: $(cat "$tmp/out")"
b=$(basename "$cloud"/*-row-*) c=$(basename "$cloud"/*-now-*)
[[ $(last "$a" priority) == night && $(last "$b" priority) == night && -e $cloud/$a/queued && -e $cloud/$b/queued && -n $(last "$c" session) && $(wc -l < "$tmp/starts") == 1 ]] ||
  fail "by day: $(cat "$cloud"/*/job "$tmp/out")"
sleep 2; [[ $(wc -l < "$tmp/starts") == 1 ]] || fail "the loop started it by day"
soon 'pgrep -f "$src/fcc-cloud _pump" > /dev/null' || fail "no loop waits for the night"
at 22; soon '[[ -n $(last "$a" session) && -n $(last "$b" session) ]]' || fail "not started at 22:00: $(cat "$cloud"/*/job)"
echo 'cloud | bad | '"$repo"' | write,priority=nights | look' > "$tmp/rows"; ! "$src/fcc-worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 && grep -q 'low or night' "$tmp/out" || fail "a wrong priority: $(cat "$tmp/out")"
echo "ok: the whole way"
