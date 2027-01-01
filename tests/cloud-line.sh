#!/usr/bin/env bash
# The line of cloud jobs: free places are filled three at a time, before the running jobs are looked at, and GitHub is asked once for
# all open jobs, not once or twice for each. Claude is a fake and GitHub a local repository: no network, no model.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin   # so that only the loops of this test are found and ended
trap 'rm -f "$tmp/jobs/.cloud"/*/queued; sleep .3; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_SESSIONS FCC_CLOUD_MACHINES FCC_CLOUD_MODEL FCC_CLOUD_MAX FCC_CLOUD_LEAN FCC_CLOUD_STEPS FCC_CLOUD_ROUNDS CODEX_THREAD_ID
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"; echo 9 > "$cloud/.max"
fail() { echo "FAIL: $*"; tail -n 20 "$tmp/err" "$tmp/out" 2>/dev/null || true; exit 1; }
soon() { for _ in $(seq 100); do ! eval "$1" || return 0; sleep .2; done; return 1; }


# A start takes a second; `peak` holds how many were under way together.
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
[[ $1 != -p ]] || { echo '{"ok": true}'; exit; }
: > "$FAKE/now.$$"; ls "$FAKE" | grep -c '^now\.' >> "$FAKE/peak"; sleep 1; rm -f "$FAKE/now.$$"
[[ ! -e $FAKE/refuse ]] || { echo "Error: not signed in"; exit 1; }
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
real=$(command -v git)
cat > "$tmp/git" <<STUB
#!/usr/bin/env bash
case " \$* " in *' ls-remote '*) echo ls >> "$tmp/asked" ;; *' fetch '*) echo fetch >> "$tmp/asked" ;; esac
exec "$real" "\$@"
STUB
chmod +x "$tmp/claude" "$tmp/git"
worker=$src/fcc-worker
mkdir "$tmp/o"; git init -q --bare "$tmp/o/r.git"; repo=$tmp/repo; git init -q "$repo"; cd "$repo"
seq 1 9 > file; git add -A; git commit -qm first; git remote add origin "$tmp/o/r.git"; git push -q origin main; base=$(git rev-parse HEAD)
git -C "$tmp/o/r.git" symbolic-ref HEAD refs/heads/main
git init -q "$tmp/two"; ( cd "$tmp/two"; echo x > x; git add -A; git commit -qm x; git init -q --bare "$tmp/o/two.git"; git remote add origin "$tmp/o/two.git"; git push -q origin main )
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true},"%s":{"hasTrustDialogAccepted":true}}}' "$repo" "$tmp/two" > "$tmp/.claude.json"

swarm() { rc=0; "$worker" swarm -f "$tmp/tasks" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
began() { grep -l '^session=' "$cloud"/*/job 2>/dev/null | wc -l; }
queued() { ls "$cloud"/*/queued 2>/dev/null | wc -l; }
idle() { pkill -f "$src/fcc-cloud _pump" || true; sleep .3; }

# One place: one runs, six wait. Then there is room for all.
echo 1 > "$cloud/.max"
for n in 1 2 3 4 5 6 7; do printf 'cloud | j%s | %s | read | look\n' "$n" "$repo"; done > "$tmp/tasks"
swarm; [[ $rc == 0 ]] || fail "the start ($rc)"
soon '[[ $(began) == 1 && $(queued) == 6 ]]' || fail "one place: $(began) began, $(queued) wait"
sleep 2; [[ $(began) == 1 ]] || fail "more than there is room for"
: > "$tmp/peak"; bash "$src/fcc-cloud" max 6 > /dev/null
soon '[[ $(began) == 6 && $(queued) == 1 ]]' || fail "six places: $(began) began, $(queued) wait"
[[ $(sort -n "$tmp/peak" | tail -n 1) == 3 ]] || fail "starts under way together: $(tr '\n' ' ' < "$tmp/peak")"
echo "ok: free places are filled three at a time, and never more than there are"

# Six are open and nothing is new: one question. An answer is still seen at once.
idle; : > "$tmp/asked"; bash "$src/fcc-cloud" status > "$tmp/out"
idle; [[ $(grep -c running "$tmp/out") == 6 ]] || fail "status: $(cat "$tmp/out")"
(( $(grep -c ls "$tmp/asked") <= 2 )) && ! grep -q fetch "$tmp/asked" || fail "asked GitHub too often: $(sort "$tmp/asked" | uniq -c)"
one=$(basename "$(dirname "$(grep -l '^session=' "$cloud"/*/job | head -n 1)")")
( git clone -q "$tmp/o/r.git" "$tmp/vm" && cd "$tmp/vm" && git checkout -qb "fcc-cloud/$one" && git commit -q --allow-empty -m "FCC-CLOUD $one done" -m report && git push -q origin HEAD ) || fail "the answer"
bash "$src/fcc-cloud" status > "$tmp/out"; [[ $(cat "$cloud/$one/state") == done ]] || fail "the answer is not seen: $(cat "$tmp/out")"
soon '[[ $(began) == 7 && $(queued) == 0 ]]' || fail "the last one did not get the place"
echo "ok: one question for all, and an answer is seen"

# A start that is refused ends its own job only.
: > "$tmp/refuse"; bash "$src/fcc-cloud" max 1 > /dev/null; printf 'cloud | bad | %s | read | look\n' "$repo" > "$tmp/tasks"; swarm
bash "$src/fcc-cloud" max 20 > /dev/null
soon 'grep -qx failed "$cloud"/*-bad-*/state 2>/dev/null' || fail "a refused start: $(cat "$cloud"/*-bad-*/state 2>/dev/null)"
[[ $(cat "$cloud"/*/state | sort | uniq -c | tr -s ' \n' ' ') == ' 1 done 1 failed ' ]] || fail "others were touched"
echo "ok: a refused start"

# One ceiling for jobs and machines: of four places one is kept for a machine, the rest of the line waits and says so.
idle; rm -f "$cloud"/*/queued; for f in "$cloud"/*/job; do [[ -s ${f%/job}/state ]] || echo stopped > "${f%/job}/state"; done
export FCC_CLOUD_SESSIONS=4; before=$(began)
for n in 1 2 3 4 5; do printf 'cloud | c%s | %s | read | look\n' "$n" "$repo"; done > "$tmp/tasks"; rm -f "$tmp/refuse"
swarm; soon '[[ $(( $(began) - before )) == 3 ]]' || fail "three of four places: $(( $(began) - before ))"
sleep 2; [[ $(( $(began) - before )) == 3 && $(queued) == 2 ]] || fail "the jobs took the place of the machine: $(( $(began) - before )) began, $(queued) wait"
said='0 work, 3 are starting, at most 4 may work at once (FCC_CLOUD_SESSIONS), 2 wait for a place'
bash "$src/fcc-cloud" max 70 > "$tmp/out"; grep -qxF "$said" "$tmp/out" && grep -qx '70 jobs are more than that, so the lower number counts' "$tmp/out" || fail "max above the ceiling: $(cat "$tmp/out")"
bash "$src/fcc-cloud" status > "$tmp/out" 2> "$tmp/err"; grep -qxF "$said" "$tmp/err" && ! grep -q 'wait for a place' "$tmp/out" || fail "status: $(cat "$tmp/err")"
"$worker" status > "$tmp/out"; grep -qxF "$said" "$tmp/out" || fail "fcc-worker status: $(cat "$tmp/out")"
idle; unset FCC_CLOUD_SESSIONS
echo "ok: jobs and machines share one ceiling"

# A row says how urgent it is, by an option or by a line of its task.
mkdir "$tmp/rows"; row() { printf '%s' "$2" > "$tmp/rows/task.md"; printf 'pri | read%s | @task.md\n' "$1" > "$tmp/rows/f"; rc=0; FCC_CLOUD_MAX=1 bash "$src/fcc-cloud" swarm -f "$tmp/rows/f" > "$tmp/out" 2> "$tmp/err" || rc=$?; }
says() { row "$1" "$2"; [[ $rc == 0 ]] && grep -qx "priority=$3" "$cloud/$(tail -n 1 "$tmp/out")/job" || fail "priority $3: $rc $(cat "$tmp/err")"; }
echo 1 > "$cloud/.max"
says '' 'look' normal; says ',model=haiku,time=60,priority=high' 'look' high
says '' $'look\nPRIORITY: low\nmore' low; says ',priority=high' $'PRIORITY: low\n' high; says '' 'say PRIORITY: high in a sentence' normal
row ',priority=soon' look; [[ $rc == 2 ]] && grep -q 'bad priority' "$tmp/err" || fail "a wrong priority: $rc"
idle
echo "ok: a row says how urgent it is"

# The order and what is learned, with the functions themselves, records made by hand and a clock that stands still.
sed '/^case \${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
real=$(command -v date)
cat > "$tmp/date" <<STUB
#!/usr/bin/env bash
[[ "\$*" != +%s || ! -s $tmp/clock ]] || exec cat "$tmp/clock"
exec "$real" "\$@"
STUB
chmod +x "$tmp/date"
export FCC_WORKER_DIR=$tmp/hand; hand=$tmp/hand/.cloud; now=1800000000
clock() { now=$((now + $1)); echo "$now" > "$tmp/clock"; }
lib() { bash -c '. "$1"; shift; "$@"' "$src/fcc-cloud" "$tmp/lib.sh" "$@"; }
fresh() { rm -rf "$tmp/hand"; mkdir -p "$hand" "$tmp/hand/.server"; echo 500 > "$hand/.max"; i=0; clock 100000; }
job() {  # NAME WINDOW [LINE...] → id; started now
  i=$((i + 1)); id=$(printf '0101-%06d-%s-%04x' "$i" "$1" "$i"); mkdir "$hand/$id"
  echo "session=$2" > "$tmp/hand/.server/$id"; { printf 'name=%s\naccess=write\nlean=1\nstarted=%s\n' "$1" "$now"; printf '%s\n' "${@:3}"; } > "$hand/$id/job"
}
waits() { job "$@"; touch "$hand/$id/queued"; }
works() { job "$1" "$2" session=s "${@:3}"; printf 'is=s beat \nlooked=%s\n' "$now" > "$hand/$id/beat"; }
line() {  # all that wait, each started as its turn comes
  local id out=""
  while id=$(lib next_job); do out+="${out:+ }$(lib called "$id")"; rm "$hand/$id/queued"; done; echo "$out"
}
fresh
waits low a priority=low; waits plain a; waits reads b access=read; waits urgent b priority=high; waits dull a access=read priority=low
waits old a priority=low queued_at=$((now - 7300)); waits older a queued_at=$((now - 9000)); waits after a after=0101-000000-x-0001
got=$(line); [[ $got == 'older old reads urgent plain low dull' ]] || fail "the order of the line: $got"
fresh
works r a; works r a; works r b
for n in 1 2 3 4; do waits "a$n" a; done; waits b1 b; waits c1 c; waits c2 c
got=$(line); [[ $got == 'c1 b1 c2 a1 a2 a3 a4' ]] || fail "windows do not share: $got"
fresh
for n in $(seq 300); do job "over$n" a; echo done > "$hand/$id/state"; done; waits one a
bash -xc '. "$1"; next_job' "$src/fcc-cloud" "$tmp/lib.sh" > "$tmp/out" 2> "$tmp/trace"; [[ $(cat "$tmp/out") == "$id" ]] || fail "after many old jobs"
(( $(grep -cE '^\++ (date|cat|sed|awk|stat|grep) ' "$tmp/trace") <= 2 )) || fail "a process for each old job"
echo "ok: the order of the line, shared between the windows"

kept=$hand/.sessions-$(printf aNone | sha256sum | cut -c1-16)   # of the one account here
knows() { [[ $(sed -n 's/^sessions=//p' "$kept" 2> /dev/null) == "$1" ]] || fail "$2: $(cat "$kept" 2>&1)"; }
silent() { for id in "$@"; do printf 'is=s  \nlooked=%s\n' "$now" > "$hand/$id/beat"; done; }
places() { bash "$src/fcc-cloud" _places > "$tmp/out"; }
starts() { lib take "$1"; }   # does it get a place?
fresh
for n in $(seq 17); do works w a; done
places; [[ $(cat "$tmp/out") == '17 work, Claude lets about 28 work at once, 0 wait for a place' ]] || fail "the first number: $(cat "$tmp/out")"
job lost a session=s; one=$id; clock 200; silent "$one"; places; grep -q '17 work, 1 are starting' "$tmp/out" || fail "judged too early: $(cat "$tmp/out")"
clock 50; places; grep -q '17 work, 1 are starting' "$tmp/out" || fail "judged by an old look: $(cat "$tmp/out")"
silent "$one"; places; grep -q '17 work, 1 never began, Claude lets about 28' "$tmp/out" || fail "one alone: $(cat "$tmp/out")"
places; grep -q 'about 28' "$tmp/out" || fail "one counted twice: $(cat "$tmp/out")"
# Another one much later is again one alone.
clock 900; job lost a session=s; two=$id; clock 241; silent "$one" "$two"; places; grep -q 'about 28' "$tmp/out" || fail "two far apart: $(cat "$tmp/out")"
# Its record may be gone by the time of the second.
rm -rf "${hand:?}/$two"; job lost a session=s; two=$id; clock 241; silent "$two"; places; knows 17 "two did not begin"
grep -q '^why=17 worked when two sessions did not begin$' "$kept" && grep -qx "changed=$now" "$kept" || fail "time and reason: $(cat "$kept")"
grep -q 'two sessions did not begin, nothing new before ' "$tmp/out" || fail "it does not say why: $(cat "$tmp/out")"
rm -r "$hand"/*-w-0001 "$hand"/*-w-0002 "$hand"/*-w-0003 "$hand"/*-w-0004
waits next a; clock 290; ! starts "$id" || fail "a start right after that"
clock 11; starts "$id" || fail "no start after the pause"
echo "ok: fewer when sessions do not begin"

# Right at the number a start that succeeds raises it, one at a time, and not soon after it was lowered. Three places stay for machines.
begins() { printf 'session=s\n' >> "$hand/$id/job"; printf 'is=s beat \nlooked=%s\n' "$now" > "$hand/$id/beat"; }
begins; places; knows 17 "raised within a quarter of an hour"
waits full a; ! starts "$id" || fail "the places for machines went to a job"
clock 700; places; knows 18 "a start at the number"
places; places; knows 18 "raised twice by one start"
starts "$id" || fail "the new place is not used"; places; knows 18 "raised before it has begun"
clock 30; begins; places; knows 19 "the next start"
# Machines that are open fill the kept places, and count.
for n in 1 2 3; do mkdir "$hand/0101-000000-host-000$n"; printf 'kind=host\nstarted=%s\nsession=s\nidle=600\nlife=3000\n' "$now" > "$hand/0101-000000-host-000$n/job"; done
places; grep -q '15 work, 3 are starting' "$tmp/out" || fail "machines do not count: $(cat "$tmp/out")"
waits more a; starts "$id" || fail "the last place, beside three machines"; waits more a; ! starts "$id" || fail "more than the number"
clock 601; places; grep -q '15 work, 1 are starting' "$tmp/out" || fail "machines that have ended count: $(cat "$tmp/out")"
echo "ok: more when starts succeed"

# Never below ten; by hand it stays; an unreadable file is the beginning.
fresh; works w a; job lost a session=s; one=$id; job lost a session=s; clock 241; silent "$one" "$id"
FCC_CLOUD_SESSIONS=12 places; [[ ! -e $kept ]] && grep -q 'at most 12 may' "$tmp/out" || fail "a number by hand is learned away"
places; knows 10 "the lowest"
clock 300; places; knows 10 "the same two again"
echo 'sessions=many' > "$kept"; rm -r "${hand:?}/$one"; places; grep -q 'about 28' "$tmp/out" || fail "an unreadable file: $(cat "$tmp/out")"
echo "ok: never below ten, and fixed by hand"
