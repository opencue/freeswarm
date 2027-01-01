#!/usr/bin/env bash
# `fcc-worker cloud-state`: how the cloud stands, as one line of JSON for another program. Records are made by hand, claude is a
# fake that must never be asked: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_BEGIN FCC_CLOUD_ACCOUNT FCC_CLAUDE_PROFILES FCC_CLOUD_DAY
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_SESSIONS FCC_CLOUD_MAX CODEX_THREAD_ID
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/hand" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export FCC_CLAUDE_BIN="$tmp/claude"
printf '#!/usr/bin/env bash\necho asked >> "%s/asked"; exit 1\n' "$tmp" > "$tmp/claude"; chmod +x "$tmp/claude"
fail() { echo "FAIL: $*"; exit 1; }
cloud=$tmp/hand/.cloud now=$(date +%s)
repo=$tmp/repo

signed() {  # FOLDER UUID
  mkdir -p "$1"; echo private-token > "$1/.credentials.json"
  printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"%s","organizationUuid":"o","emailAddress":"me@example.org"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$2" "$repo" > "$1/.claude.json"
}
of() { printf '%so' "$1" | sha256sum | cut -c1-16; }
one=$tmp/.claude-accounts/one two=$tmp/.claude-accounts/me@example.org three=$tmp/.config/cue/runtime/third/claude
A=$(of private-a) B=$(of private-b) C=$(of private-c)
signed "$one" private-a; signed "$two" private-b; signed "$three" private-c

i=0
job() {  # NAME CONFIG [LINE...] → id; started now
  i=$((i + 1)); id=$(printf '0101-%06d-%s-%04x' "$i" "$1" "$i"); mkdir -p "$cloud/$id"
  { printf 'name=%s\naccess=write\nlean=1\nstore=%s/.git\nconfig=%s\nstarted=%s\n' "$1" "$repo" "$2" "$now"; [[ $# -lt 3 ]] || printf '%s\n' "${@:3}"; } > "$cloud/$id/job"
  echo secret-task > "$cloud/$id/brief"
}
atwork() { job "$@" session=s; printf 'is=s beat \nlooked=%s\n' "$now" > "$cloud/$id/beat"; }
waits() { job "$@"; touch "$cloud/$id/queued"; }
over() { local state=$1; shift; job "$@"; echo "$state" > "$cloud/$id/state"; }   # STATE NAME CONFIG [LINE...]
state() { "$src/fcc-worker" cloud-state > "$tmp/out" 2> "$tmp/err" || fail "exit $?: $(cat "$tmp/err")"; [[ $(wc -l < "$tmp/out") == 1 && ! -s $tmp/err ]] || fail "not one line: $(cat "$tmp/out" "$tmp/err")"; }
is() {  # EXPRESSION WHAT: d is the answer, a the accounts by id
  python3 -I -c 'import json, sys
d = json.load(open(sys.argv[1])); a = {x["id"]: x for x in d["accounts"]}; A, B, C, now = sys.argv[3], sys.argv[4], sys.argv[5], int(sys.argv[6])
sys.exit(0 if eval(sys.argv[2]) else 1)' "$tmp/out" "$1" "$A" "$B" "$C" "$now" || fail "$2: $(cat "$tmp/out")"
}
files() { find "$tmp/hand" -printf '%p %s %T@\n' 2> /dev/null | LC_ALL=C sort; }

# No use of the cloud: no folder at all, and then an empty one. Nothing is made.
state; is 'd["accounts"] == [] and d["waiting"] == 0 and d["endsAt"] is None and d["version"] == 1 and d["at"] >= now' "no folder"
[[ ! -e $cloud ]] || fail "it made a folder for the cloud"   # its own work folder fcc-worker makes at every start
mkdir -p "$cloud/.plan"; echo "5 $((now + 3600)) 20 $((now + 500000))" > "$cloud/.plan/$A"; state; is 'd["accounts"] == []' "the plan alone is no use of the cloud"
echo "ok: an empty folder"

printf '%s\n' "$A" "$B" > "$cloud/.accounts"
printf 'sessions=20\nchanged=%s\nlowered=0\nwhy=\nfailed=\n' "$((now + 1))" > "$cloud/.sessions-$A"
echo "82 $((now + 3600)) 82 $((now + 400000))" > "$cloud/.plan/$A"
atwork work "$one"; atwork more "$one"
i=$((i + 1)); host=0101-000099-host-0063; mkdir "$cloud/$host"; touch "$cloud/$host/up"
printf 'kind=host\nconfig=%s\naccount=%s\nstarted=%s\nidle=600\nlife=3000\nsession=s\n' "$one" "$A" "$now" > "$cloud/$host/job"
job test "$one" kind=test host=$host; job test "$one" kind=test host=$host
over failed test "$one" kind=test host=$host   # a test that fails is a result, not a failed job
waits next "$one"; waits later "$one" after=0101-000001-work-0001
waits idle "$one" priority=low
over failed bad "$one"; over done good "$one"
over failed old "$one"; touch -d "@$((now - 4000))" "$cloud/$id/state"
echo "$now Error: cannot read /home/someone/private folder, ask boss@example.org with sk-ant-0123456789abcdefghijklmnop" > "$cloud/.refused-$B"

before=$(files); state
[[ $(files) == "$before" ]] || fail "it changed something: $(diff <(echo "$before") <(files))"
[[ ! -e $tmp/asked ]] || fail "claude was asked"
is 'sorted(a) == sorted([A, B, C]) and list(d) == ["version", "at", "accounts", "waiting", "endsAt"]' "the accounts"
is 'all(list(x) == ["id", "name", "shares", "first", "week", "hours", "canUse", "willUse", "working", "max", "jobs", "tests", "waiting", "held", "failedLastHour", "refused"] for x in a.values())' "the keys"
is 'a[A]["name"] == "one" and a[B]["name"] == B[:8] and a[C]["name"] == "third"' "names, never an address"
is 'a[A]["shares"] and a[B]["shares"] and not a[C]["shares"]' "who shares"
is 'a[A]["week"]["used"] == 82 and a[A]["week"]["resetsAt"] == now + 400000 and a[A]["hours"] == {"used": 82, "resetsAt": now + 3600}' "the plan"
is 'a[B]["week"] is None and a[B]["hours"] is None and a[C]["week"] is None' "a plan that is not known"
is '(a[A]["working"], a[A]["max"], a[A]["jobs"], a[A]["tests"]) == (3, 20, 2, 2)' "at work"
is '(a[A]["waiting"], a[A]["held"], a[A]["failedLastHour"]) == (2, 1, 1) and d["waiting"] == 2' "the line"
is '(a[B]["working"], a[B]["max"], a[B]["waiting"], a[B]["failedLastHour"]) == (0, 28, 0, 0)' "an account with nothing to do"
is 'a[A]["refused"] is None and a[B]["refused"].startswith("Error: cannot read redacted")' "a refused account"
! grep -qE 'example\.org|private-token|sk-ant|secret-task|/home|someone|'"$tmp" "$tmp/out" || fail "it tells too much: $(cat "$tmp/out")"
is 'd["endsAt"] is None' "under three finished"
over done good2 "$one"; state; is 'd["endsAt"] == d["at"] + 4 * 3600 // 3' "two at work and two waiting, three an hour"
echo "ok: what stands"

# Its week ends within a working day, whatever the hour of this test: new jobs go there first. Not when it does not share.
export FCC_CLOUD_DAY=0-24
echo "5 $((now + 3600)) 60 $((now + 50000))" > "$cloud/.plan/$A"; state; is 'a[A]["first"] and not a[B]["first"]' "first"
echo "$B" > "$cloud/.accounts"; state; is 'not a[A]["first"] and not a[A]["shares"]' "one alone shares with nobody"
unset FCC_CLOUD_DAY
# Used up before the week begins anew.
echo "5 $((now + 3600)) 50 $((now + 475200))" > "$cloud/.plan/$A"; state
is 'abs(a[A]["week"]["usedUpAt"] - (now + 129600)) <= 30' "used up at this pace"
echo "ok: the week"

# A writer that holds the lock is waited for two seconds, not for ever.
exec 9>> "$cloud/.lock"; flock 9; SECONDS=0; state; (( SECONDS <= 4 )) || fail "it waited $SECONDS s"; exec 9>&-
# Quick with 2000 old jobs.
for n in $(seq 2000); do d=$cloud/$(printf '0101-%06d-past-%04x' "$((n + 1000))" "$n"); mkdir "$d"; printf 'name=past\nconfig=%s\naccount=%s\n' "$one" "$A" > "$d/job"; echo done > "$d/state"; touch -d "@$((now - 90000))" "$d/state"; done
start=$(date +%s%N); state; took=$(( ($(date +%s%N) - start) / 1000000 ))
(( took < ${FCC_TEST_LIMIT_MS:-1000} )) || fail "2000 old jobs took $took ms"
echo "ok: 2000 old jobs in $took ms"
