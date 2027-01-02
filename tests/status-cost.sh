#!/usr/bin/env bash
# fcc-worker status: one look for all windows, and a look that costs next to nothing. Made-up records, no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
worker=$bin/fcc-worker
tmp=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_HOME="$tmp/.fcc" FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$tmp/bin" FCC_LANG=en LC_ALL=C.UTF-8 GIT_CONFIG_GLOBAL=/dev/null
unset TMUX TMUX_PANE CLAUDE_CONFIG_DIR FCC_SERVER_POLL FCC_STATUS_TTL CODEX_THREAD_ID XDG_STATE_HOME
jobs=$FCC_WORKER_DIR list=$FCC_WORKER_DIR/.server
fail() { echo "FAIL: $*"; exit 1; }
until_true() { local i; for i in {1..100}; do "$@" && return; sleep .1; done; fail "timed out: $*"; }

# Everything is the real thing but the launcher, which writes down who asked it and may be slow.
mkdir -p "$tmp/bin" "$jobs/.checks" "$list" "$jobs/.cloud" "$tmp/proj/scripts"
ln -s "$bin"/* "$tmp/bin"
launcher=$tmp/proj/scripts/server-worker.sh
printf '#!/bin/sh\necho "$1" >> "$HOME/asked"; sleep "$(cat "$HOME/slow" 2>/dev/null || echo 0)"\nexit 96\n' > "$launcher"
touch "$tmp/asked"

sleep 600 & alive=$!
now=$(date +%s)
worker() {  # ID EXIT TASK; no EXIT: it runs
  mkdir "$jobs/$1"
  printf 'kind=free\nmodel=lab/some-model\nname=%s\n' "$1" > "$jobs/$1/meta"; printf '%s\n' "$3" > "$jobs/$1/prompt.txt"
  echo "$alive" > "$jobs/$1/pid"; echo '{}' > "$jobs/$1/out.json"
  [[ -z $2 ]] || echo "$2" > "$jobs/$1/exit"
}
record() {  # ID STATE [LINE]
  printf 'name=%s\nstate=%s\nsince=%s\nseen=%s\nscript=%s\n%s' "job $1" "$2" "$now" "$now" "$launcher" "${3:+$3$'\n'}" > "$list/$1"
}
for i in {1000..1529}; do worker "0101-10$i-old" $((i % 9 ? 0 : 124)) "task $i"; done
for i in {1..10}; do worker "0101-20$((1000 + i))-open" "" "open task $i"; done
for i in {1000..2049}; do record "0101-1$i${i:3}-far-ab12" "$([[ $((i % 7)) == 0 ]] && echo failed || echo done)"; done
for i in {10..19}; do record "0101-2100$i-far-ab12" running; done
touch "$list/.asked"
all=$(($(ls "$jobs" | wc -l) + $(ls "$list" | wc -l)))
[[ $all == 1600 ]] || fail "made up: $all"

if command -v strace > /dev/null && strace -f -o /dev/null true 2> /dev/null; then
  # A process is a successful fork: a thread is none, and what is only traced (execve) would count twice.
  cost() { strace -f -qq -e trace=fork,vfork,clone,clone3 -o "$tmp/trace" "$@" > "$tmp/out"; grep -E '= [0-9]+$' "$tmp/trace" | grep -vc CLONE_THREAD || true; }
else
  # Only the programs, not the subshells.
  mkdir "$tmp/count"
  for p in awk basename bash cat date dirname find flock git grep head ls mkdir mv python3 readlink realpath rm sed seq setsid sleep sort stat tail touch tr wc; do
    real=$(command -v "$p") || continue
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$p" "$tmp/trace" "$real" > "$tmp/count/$p"
  done
  chmod +x "$tmp/count"/*
  cost() { : > "$tmp/trace"; PATH=$tmp/count:$PATH "$@" > "$tmp/out"; wc -l < "$tmp/trace"; }
fi
cpu() {  # COMMAND… → ms of processor time, its children included
  python3 -c 'import os,subprocess,sys; subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL); t = os.times(); print(int(1000 * (t.children_user + t.children_system)))' "$@"
}
older() { touch -d '-1 minute' "$jobs"/.status/[0-9]*; }   # not read again by its time, but by what stands in it

n=$(cost "$worker" status --all); cp "$tmp/out" "$tmp/first"
[[ $(wc -l < "$tmp/first") == 1600 ]] || fail "lines: $(wc -l < "$tmp/first")"
(( n < 60 )) || fail "the first look started $n processes"
echo "ok: the first look, $n processes"
n=$(cost "$worker" status --all); cmp "$tmp/out" "$tmp/first" || fail "another answer"
(( n < 10 )) || fail "the kept answer took $n processes"
echo "ok: the kept answer, $n processes"
n=$(FCC_STATUS_TTL=0 cost "$worker" status --all); cmp "$tmp/out" "$tmp/first" || fail "the second look says something else"
(( n < 60 )) || fail "a second look started $n processes"
n=$(FCC_STATUS_TTL=0 cost "$worker" status); (( n < 60 )) || fail "the short list started $n processes"
ms=99999; for _ in 1 2 3; do m=$(FCC_STATUS_TTL=0 cpu "$worker" status --all); (( m >= ms )) || ms=$m; done   # the best: a busy computer makes all slower
(( ms < 500 )) || fail "a look took $ms ms of processor time"
echo "ok: a look at 1600 records, $n processes, $ms ms of processor time"
[[ ! -s $tmp/asked ]] || fail "the server was asked though it was not due"

# What is over is not opened again before it changes: a mark that only the kept answer has is still told. What changed is.
kept=$(echo "$jobs"/.status/[0-9]*); [[ -f $kept ]] || fail "one answer expected: $kept"
sed -i '/^S0101-110000-far-ab12 /s/job .*/KEPT/; /^L0101-101001-old /s/task .*/KEPT/' "$kept"; touch "$kept"
look() { FCC_STATUS_TTL=0 "$worker" status --all > "$tmp/out"; }
look; [[ $(grep -c KEPT "$tmp/out") == 2 ]] || fail "opened again: $(grep -E '^0101-(110000|101001)' "$tmp/out")"
record 0101-110000-far-ab12 failed; echo 124 > "$jobs/0101-101001-old/exit"; look
grep -q '^0101-110000-far-ab12 .*failed .*\[server\] job 0101-110000' "$tmp/out" && grep -q '^0101-101001-old .*timeout .* task 1001' "$tmp/out" ||
  fail "a change is not seen: $(grep -E '^0101-(110000|101001)' "$tmp/out")"
echo "ok: only what changed is opened"

rm -r "$jobs"/0101-101[1-9]* "$jobs"/0101-1010[1-9]* "$list"/0101-1[1-9]*   # a few are enough from here on
touch "$jobs/.status/changed"

# A change made here is in the next answer, without any wait.
"$worker" status --all > "$tmp/out"; grep -q '^0101-210010-far.*running' "$tmp/out" || fail "running: $(grep 210010 "$tmp/out")"
printf '#!/bin/sh\nexit 0\n' > "$launcher"
"$worker" stop 0101-210010-far-ab12 > /dev/null; "$worker" status --all > "$tmp/out"
grep -q '^0101-210010-far.*stopped' "$tmp/out" || fail "stopped: $(grep 210010 "$tmp/out")"
echo 0 > "$jobs/0101-201001-open/exit"; "$worker" clean --days 0 > /dev/null 2>&1; "$worker" status --all > "$tmp/out"
! grep -q -- '-old ' "$tmp/out" && grep -q -- '-open .*running' "$tmp/out" || fail "clean: $(head -5 "$tmp/out")"
echo "ok: a change of ours is seen at once"

# Language: every window has its own words, also from the same records at the same moment.
worker 0101-300001-held 75 "held task"; printf 'waiting_reason=low memory: 5 MiB free\n' >> "$jobs/0101-300001-held/meta"
touch "$jobs/.status/changed"
for _ in 1 2; do
  [[ $(FCC_LANG=hu FCC_STATUS_TTL=60 "$worker" status --all) == *"újra lehet próbálni"* ]] || fail "Hungarian"
  [[ $(FCC_LANG=en FCC_STATUS_TTL=60 "$worker" status --all) == *"can be retried"* ]] || fail "English"
done
mkdir "$tmp/.claude"; echo '{"env": {"language": "x"}, "language": "Magyar"}' > "$tmp/.claude/settings.json"
[[ $(env -u FCC_LANG "$worker" status --all) == *"újra lehet próbálni"* ]] || fail "the language of the settings"
echo "ok: the words of one window do not get into another"

# Word for word what `status` has always said, of records that need more than one look.
(
  export FCC_WORKER_DIR=$tmp/words; w=$tmp/words; mkdir -p "$w/.checks" "$w/.server" "$w/.cloud"/0101-1000{04-four-0004,05-five-0005,06-six-0006} "$w"/0101-00000{1-a,2-b,3-c,4-d}
  printf 'kind=free\nmodel=evil\n' | tee "$w"/0101-00000{1-a,2-b}/meta > /dev/null
  printf 'model=real/one\n' | tee "$w"/.checks/0101-00000{1-a,2-b}.policy > /dev/null; echo pinned=1 >> "$w/.checks/0101-000002-b.policy"
  printf 'model=real/two\n' | tee "$w"/.checks/0101-00000{1-a,2-b}.policy.selection > /dev/null
  printf '[swarm rules]\n- a\n\n\nreal task\n\nmore' > "$w/0101-000001-a/prompt.txt"; printf 'árvíztűrő tükörfúrógép ütvefúrógép árvíztűrő tükörfúrógép' > "$w/0101-000002-b/prompt.txt"
  echo 0 | tee "$w"/0101-00000{1-a,2-b}/exit > /dev/null; echo 3 | tee "$w"/0101-00000{3-c,4-d}/exit > /dev/null
  printf 'kind=free\nmodel=a/b/c\nengine=codex\ncheck_result=fail' > "$w/0101-000003-c/meta"; printf 'kind=free\nmodel=m\naccount=codex:work\n' > "$w/0101-000004-d/meta"
  cloud=$tmp/bin/fcc-cloud
  put() { printf "name=$2\nstate=$3\nsince=$now\nseen=$((now - $4))\nscript=$5\n$6" > "$w/.server/$1"; }
  put 0101-100001-one-0001 one running 0 "$launcher" ''; put 0101-100002-two-0002 two queued 900 "$launcher" 'ahead=3\nahead=4\n'
  put 0101-100003-three-0003 three done 0 "$cloud" 'reason=because'; put 0101-100004-four-0004 four queued 0 "$cloud" 'ahead=1\n'
  printf 'after=0101-100003-three-0003 0101-100001-one-0001\n' > "$w/.cloud/0101-100004-four-0004/job"; touch "$w/.cloud/0101-100004-four-0004/queued"
  mkdir "$w/.cloud/0101-100003-three-0003"; echo done > "$w/.cloud/0101-100003-three-0003/state"
  put 0101-100005-five-0005 five running 0 "$cloud" ''; echo stuck=1300 > "$w/.cloud/0101-100005-five-0005/beat"
  git init -q "$tmp/store"; commit() { git -C "$tmp/store" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x; }; commit
  printf 'store=%s\nbase=%s\n' "$tmp/store/.git" "$(git -C "$tmp/store" rev-parse HEAD)" > "$w/.cloud/0101-100006-six-0006/job"; echo lost > "$w/.cloud/0101-100006-six-0006/state"
  put 0101-100006-six-0006 six lost 0 "$cloud" ''; touch -d "@$now" "$w/.server/.asked"
  cat > "$tmp/words.want" <<'WANT'
0101-000001-a                      done        [two] real task  more 
0101-000002-b                      done        [one] árvíztűrő tükörfúrógép ütvefúrógép árvíztűrő tükörf
0101-000003-c                      check-failed [codex·c] 
0101-000004-d                      failed(3)   [codex:work] 
0101-100001-one-0001               running    [server] one
0101-100002-two-0002               queued     [server] two (4 before it) (no answer from the server for 15 min)
0101-100003-three-0003             done       [cloud] three (opus: because)
0101-100004-four-0004              queued     [cloud] four (waiting for: one)
0101-100005-five-0005              running    [cloud] five ⚠ no progress for 21 min
0101-100006-six-0006               lost       [cloud] six
WANT
  for _ in 1 2; do FCC_STATUS_TTL=0 "$worker" status --all > "$tmp/out"; diff "$tmp/words.want" "$tmp/out" || fail "other words"; done
  # `result` fetches the branch of a lost job: its line changes though its record does not.
  echo x > "$tmp/store/f"; git -C "$tmp/store" add f; commit; git -C "$tmp/store" update-ref refs/fcc-cloud/0101-100006-six-0006 HEAD
  FCC_STATUS_TTL=0 "$worker" status --all > "$tmp/out"; grep -q 'six (partial work is on the branch: git fetch origin fcc-cloud/0101-100006-six-0006)$' "$tmp/out" || fail "the branch is not seen"
)
echo "ok: the same words as before"

# Somebody keeps the lock of the cloud jobs: the rows come all the same, only without the line about places.
(
  export FCC_WORKER_DIR=$tmp/words; exec 7>> "$tmp/words/.cloud/.lock"; flock 7
  FCC_STATUS_TTL=0 timeout 20 "$worker" status --all > "$tmp/out" 7>&- || fail "status hangs on the lock of the cloud jobs"
  grep -q '^0101-100005-five-0005 ' "$tmp/out" || fail "no rows while the lock of the cloud jobs is held"
)
# A record written by fcc-cloud itself: no window gets the answer from before it.
(
  export FCC_WORKER_DIR=$tmp/words; id=0101-100005-five-0005; rm -f "$tmp/words/.status/changed"
  FCC_SESSION_ID=window-1 bash "$bin/fcc-cloud" _own "$id" force || fail "the job was not taken"
  grep -qx session=window-1 "$tmp/words/.server/$id" && [[ -f $tmp/words/.status/changed ]] || fail "fcc-cloud changed a record unseen"
)
# Nobody reads what one window prints: the others do not wait for it.
(
  export FCC_WORKER_DIR=$tmp/words FCC_STATUS_TTL=0; for i in {1..700}; do printf 'name=%0100d\nstate=done\n' 1 > "$tmp/words/.server/0101-2$(printf %05d "$i")-many-0001"; done
  mkfifo "$tmp/pipe"; exec 6<> "$tmp/pipe"; "$worker" status --all > "$tmp/pipe" 6>&- & reader=$!
  until_true test -s "$tmp/words/.status/start"; sleep 4
  kill -0 "$reader" || fail "the pipe took everything: the check says nothing"
  took=$(date +%s%N); "$worker" status --all > /dev/null 6>&-; took=$((($(date +%s%N) - took) / 1000000)); kill "$reader"
  (( took < 8000 )) || fail "a window waited for the reader of another: $took ms"
)
echo "ok: a held lock of the cloud jobs, a record that fcc-cloud writes"

# Somebody looks (holds the lock): the last answer at once, also an older one; none that is too old or from before a change.
"$worker" status --all > "$tmp/first"
exec 8>> "$jobs/.status/lock"; flock 8
kept=$(grep -l '|\?en|' "$jobs"/.status/[0-9]* | head -n 1)
age() { python3 -c 'import sys,time; p=sys.argv[1]; b=open(p).read().split(" ",1)[1]; open(p,"w").write("%d %s" % ((time.time()-int(sys.argv[2]))*1e6, b))' "$kept" "$1"; }
worker 0101-300002-new 0 "new task"
age 30; took=$(date +%s%N); "$worker" status --all > "$tmp/out" 8>&-; took=$((($(date +%s%N) - took) / 1000000))
cmp "$tmp/out" "$tmp/first" && (( took < 3000 )) || fail "the last answer did not come at once: $took ms"
age 61; "$worker" status --all > "$tmp/out" 8>&-
grep -q '^0101-300002-new .*done' "$tmp/out" || fail "an answer from a minute ago"
exec 8>&-
echo "ok: while somebody looks the last answer is good enough, for a minute"

# Twelve windows at once: whole answers only, and one of them looked. The RAM line calls a helper, so it tells who looked.
rm -f "$FCC_BIN_DIR/fcc_ram.py"; mkdir -p "$FCC_HOME"; touch "$FCC_HOME/adaptive-memory"
printf 'import os,time\nopen(os.environ["HOME"]+"/looks","a").write("x\\n")\ntime.sleep(float(os.environ.get("LOOK_TIME") or 1))\nprint("made up")\n' > "$FCC_BIN_DIR/fcc_ram.py"
rm -rf "$jobs/.status"; pids=()
for i in {1..12}; do "$worker" status --all > "$tmp/par-$i" & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || fail "one of twelve failed"; done
for i in {1..12}; do cmp "$tmp/par-1" "$tmp/par-$i" || fail "answer $i differs"; done
[[ $(head -n 1 "$tmp/par-1") == "RAM: made up" && $(wc -l < "$tmp/par-1") -gt 15 ]] || fail "the answer: $(head -3 "$tmp/par-1")"
[[ $(wc -l < "$tmp/looks") == 1 ]] || fail "$(wc -l < "$tmp/looks") of twelve looked"
echo "ok: twelve windows, one look"

# The one who looks is killed in the middle. Its helper lives on, yet nobody waits for it and nothing half-written is shown.
rm -rf "$jobs/.status" "$tmp/looks"
LOOK_TIME=30 "$worker" status --all > /dev/null 2>&1 & maker=$!
until_true test -s "$tmp/looks"
kill -9 "$maker"; wait "$maker" 2>/dev/null || true
echo '123 9 half' > "$jobs/.status/new"
took=$(date +%s%N); LOOK_TIME=0 "$worker" status --all > "$tmp/out"; took=$((($(date +%s%N) - took) / 1000000))
cmp "$tmp/out" "$tmp/par-1" || fail "the answer after a killed one"
(( took < 5000 )) || fail "a killed one held up the next: $took ms"
pkill -f "$FCC_BIN_DIR/fcc_ram.py" || true
kept=$(echo "$jobs"/.status/[0-9]*)
for half in '' 'x' "$(head -n 4 "$kept")"; do
  printf '%s' "$half" > "$kept"; LOOK_TIME=0 "$worker" status --all > "$tmp/out"; cmp "$tmp/out" "$tmp/par-1" || fail "a broken file was shown"
done
echo "ok: a killed look holds up nobody"

# Nowhere to keep it, or the disk is full: as it was before. (A test that runs as root can write everywhere, hence the files in the way.)
export LOOK_TIME=0
rm -rf "$jobs/.status"; : > "$jobs/.status"
"$worker" status --all > "$tmp/out" 2> "$tmp/err"; cmp "$tmp/out" "$tmp/par-1" && [[ ! -s $tmp/err ]] || fail "no folder: $(cat "$tmp/err")"
rm "$jobs/.status"; mkdir -p "$jobs/.status/lock"
"$worker" status --all > "$tmp/out" 2> "$tmp/err"; cmp "$tmp/out" "$tmp/par-1" && [[ ! -s $tmp/err ]] || fail "no lock: $(cat "$tmp/err")"
rm -r "$jobs/.status"; mkdir "$jobs/.status"
for f in new start; do
  ln -sf /dev/full "$jobs/.status/$f"
  for _ in 1 2; do "$worker" status --all > "$tmp/out" 2> "$tmp/err"; cmp "$tmp/out" "$tmp/par-1" && [[ ! -s $tmp/err ]] || fail "full disk ($f): $(cat "$tmp/err")"; done
  ! ls "$jobs"/.status/[0-9]* > /dev/null 2>&1 || fail "a cut answer was kept"
  rm "$jobs/.status/$f"
done
echo "ok: nowhere to write"

# The question to the server: once, whoever wants it, and who needs no fresh answer does not stand in line.
printf '#!/bin/sh\necho "$1" >> "$HOME/asked"; sleep "$(cat "$HOME/slow")"; exit 96\n' > "$launcher"
session=who; for f in "$list"/0101-21*; do echo "session=$session" >> "$f"; done
due() { touch -d '-2 minutes' "$list/.asked"; rm -f "$list/.begun"; : > "$tmp/asked"; }
echo 4 > "$tmp/slow"; due
"$worker" _server_refresh & asking=$!
until_true test -s "$tmp/asked"
took=$(date +%s%N); "$worker" _server_refresh; took=$((($(date +%s%N) - took) / 1000000))
kill -0 "$asking" 2>/dev/null && (( took < 3000 )) || fail "stood in line: $took ms"
FCC_SERVER_POLL=0 "$worker" _server_refresh
! kill -0 "$asking" 2>/dev/null || fail "stop and result need an answer of now"
[[ $(wc -l < "$tmp/asked") == 2 ]] || fail "asked: $(wc -l < "$tmp/asked")"
echo "ok: only who needs a fresh answer waits"

# The HUD calls the fcc-worker beside it: a folder with a copy of it and a stand-in that tells that it was called.
mkdir "$tmp/hud"; for f in "$bin"/*; do ln -s "$f" "$tmp/hud/"; done
rm "$tmp/hud/claude-fcc-hud" "$tmp/hud/fcc-worker"; cp "$bin/claude-fcc-hud" "$tmp/hud/"
printf '#!/bin/sh\necho "$1" >> "$HOME/started"\n' > "$tmp/hud/fcc-worker"; chmod +x "$tmp/hud/fcc-worker"
hud() { echo "{\"session_id\":\"$session\"}" | NO_COLOR=1 COLUMNS=140 "$tmp/hud/claude-fcc-hud" > /dev/null; }
started() { sleep .5; [[ $(cat "$tmp/started" 2>/dev/null | wc -l) == "$1" ]] || fail "$2: $(cat "$tmp/started" 2>/dev/null | wc -l)"; }
due; pids=(); for _ in {1..8}; do hud & pids+=($!); done; for p in "${pids[@]}"; do wait "$p"; done
started 1 "eight windows started"
hud; started 1 "due a moment ago"
touch -d '-2 minutes' "$list/.begun"; exec 8>> "$list/.asking"; flock 8
hud 8>&-; started 1 "started while one asks"
exec 8>&-; hud; started 2 "nobody asks any more"
touch -d '-2 minutes' "$list/.begun" "$list/.asked"; hud; started 3 "due again"
# `status` goes by the same mark.
echo 0 > "$tmp/slow"; due; touch "$list/.begun"; FCC_STATUS_TTL=0 "$worker" status --all > /dev/null; sleep 1
[[ ! -s $tmp/asked ]] || fail "status asked though a HUD had just started it"
due; FCC_STATUS_TTL=0 "$worker" status --all > /dev/null; until_true test -s "$tmp/asked"
echo "ok: one question for all windows"
