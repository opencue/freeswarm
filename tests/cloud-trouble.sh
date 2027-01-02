#!/usr/bin/env bash
# Every cloud job that is given up keeps a plain reason with what was last seen of it, and `fcc-worker cloud-trouble` shows in one look
# what went wrong. Records are made by hand and the repository of the jobs does not exist: no network, no model.
set -euo pipefail
src=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
cp -r "$src" "$tmp/bin"; src=$tmp/bin
trap 'pkill -f "$src/fcc-cloud _pump" || true; rm -rf -- "$tmp"' EXIT
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_LOOP_ID FCC_CLOUD_STUCK FCC_CLOUD_BEGIN FCC_CLOUD_END CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR TMUX TMUX_PANE
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$src" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en FCC_CLOUD_PUMP=1 TZ=UTC
cloud=$tmp/jobs/.cloud; mkdir -p "$cloud"
fail() { echo "FAIL: $*"; exit 1; }
worker="$src/fcc-worker"
trouble() { "$worker" cloud-trouble "$@" > "$tmp/report" 2> "$tmp/err" || fail "exit $?: $(cat "$tmp/err")"; [[ ! -s $tmp/err ]] || fail "$(cat "$tmp/err")"
  head -n 1 "$tmp/report" > "$tmp/summary"; tail -n +2 "$tmp/report" > "$tmp/out"
  grep -qE '^[0-9]+ finished, [0-9]+ lost, [0-9]+ started again' "$tmp/summary" || fail "summary: $(cat "$tmp/report")"
}
lib() { bash -c 'set -u; . "$1"; shift; "$@"' x "$tmp/lib.sh" "$@"; }
sed '/^case ${1:-} in$/,$d' "$src/fcc-cloud" > "$tmp/lib.sh"
now=$(date +%s)
job() {  # ID [LINE...]
  mkdir -p "$cloud/$1"
  printf '%s\n' "name=x" "lean=1" "url=$tmp/nowhere" "store=$tmp/nowhere" "base=0" "time=900" "session=session_01$1" "account=aaaaaaaaaaaaaaaa" "started=$((now - 90000))" "${@:2}" > "$cloud/$1/job"
}
why() { cat "$cloud/$1/why" 2> /dev/null || true; }

trouble; [[ $(cat "$tmp/out") == "nothing went wrong" ]] || fail "empty: $(cat "$tmp/out")"

# 1. A job that is given up says what was last seen of it, whether it was started anew and how many of its account went with it.
a=0101-120000-silent-0001; b=0101-120000-never-0002; c=0101-120000-other-0003; q=0101-120000-line-0004; better=0101-120000-better-0005
job "$a" again=abc again= again=def
printf 'is=session_01%s x y\nlooked=%s\nstill=1830\nbegan=%s\nstuck=0\n' "$a" "$now" "$((now - 90000))" > "$cloud/$a/beat"
printf 'at=x\nstep=7\nnote=private words\n' > "$cloud/$a/progress"
job "$b"; job "$c" account=bbbbbbbbbbbbbbbb; job "$q" session= 
echo "queued_at=$((now - 50000))" >> "$cloud/$q/job"; : > "$cloud/$q/queued"
job "$better" session= "queued_at=$((now - 50000))"; : > "$cloud/$better/queued"; echo "never started: no room (tried 3 times)" > "$cloud/$better/why"
for id in "$c" "$a" "$b" "$q" "$better"; do lib refresh "$id" > /dev/null 2>&1 || true; [[ $(cat "$cloud/$id/state") == lost ]] || fail "$id is not lost"; done
[[ $(why "$c") == "GitHub did not answer [never gave a sign; not started anew; 0 others of its account lost within 15 minutes]" ]] || fail "c: $(why "$c")"
[[ $(why "$a") == "GitHub did not answer [last sign 30 minutes ago at step 7; started anew 2 time(s); 0 others of its account lost within 15 minutes]" ]] || fail "a: $(why "$a")"
[[ $(why "$b") == "GitHub did not answer [never gave a sign; not started anew; 1 others of its account lost within 15 minutes]" ]] || fail "b: $(why "$b")"
[[ $(why "$q") == "waited 12 hours in the line [never gave a sign; not started anew; 2 others of its account lost within 15 minutes]" ]] || fail "q: $(why "$q")"
[[ $(why "$better") == "never started: no room (tried 3 times)" ]] || fail "a better reason is gone: $(why "$better")"
echo "ok: every lost job says what was seen of it"

# 2. A look that was under way when the job was given up does not take its reason away.
lib note_life "$b" > /dev/null 2>&1 || true
[[ $(why "$b") == "GitHub did not answer ["* ]] || fail "the reason was removed: $(why "$b")"
echo "ok: the reason of a lost job stays"

# 3. Every place that writes `lost` gives a reason first.
bad=$(grep -nE 'echo lost[^|]*> ?"[^"]*state"|echo lost \| tee' "$src/fcc-cloud" | while IFS=: read -r n _; do
  sed -n "$((n - 3)),${n}p" "$src/fcc-cloud" | grep -q lost_because || echo "$n"; done)
[[ -z $bad ]] || fail "lost without a reason in line $bad"
echo "ok: no lost without a reason"

# 4. One line for each reason and account, the most frequent first; ids, numbers and dates do not part them.
rm -rf "$cloud"; mkdir -p "$cloud"
end() {  # ID STATE WHY [LINE...]
  job "$1" "${@:4}"; echo "$2" > "$cloud/$1/state"; [[ -z $3 ]] || echo "$3" > "$cloud/$1/why"
}
end 0101-100000-a-0001 lost "silent for 31 minutes [never gave a sign; not started anew; 3 others of its account lost within 15 minutes]" "config=$tmp/work/claude"
end 0101-100000-b-0002 lost "silent for 44 minutes [never gave a sign; started anew 1 time(s); 9 others of its account lost within 15 minutes]" "config=$tmp/work/claude"
end 0101-100000-c-0003 failed "" "config=$tmp/me@example.com"
end 0101-100000-d-0004 failed "" session= ; echo "cannot reach https://me:hidden@x.test/y on 2027-01-01" > "$cloud/0101-100000-d-0004/start.log"
end 0101-100000-e-0005 lost "closed: the machine was idle" kind=host
end 0101-100000-f-0006 lost "the machine did not begin in time" kind=host
end 0101-100000-g-0007 done "" again=abc again=def
end 0101-100000-h-0008 lost "long ago"; touch -d '-30 hours' "$cloud/0101-100000-h-0008/state"
touch -d "@$((now - 600))" "$cloud/0101-100000-a-0001/state"
trouble
grep -qxF '2 finished, 3 lost, 1 started again — silent for N minutes (never gave a sign) (2), its worker reported it as failed (1)' "$tmp/summary" || fail "totals: $(cat "$tmp/summary")"
[[ $(wc -l < "$tmp/out") == 4 ]] || fail "lines: $(cat "$tmp/out")"
head -n 1 "$tmp/out" | grep -qE '^2  work  first [0-9-]+ [0-9:]+  last [0-9-]+ [0-9:]+  e\.g\. 0101-100000-b-0002  silent for N minutes \(never gave a sign\)$' || fail "first: $(cat "$tmp/out")"
grep -q '  redacted .*its worker reported it as failed$' "$tmp/out" || fail "failed: $(cat "$tmp/out")"
grep -q 'never started: cannot reach URL on DATE$' "$tmp/out" || fail "start.log: $(cat "$tmp/out")"
grep -q 'the machine did not begin in time$' "$tmp/out" || fail "host: $(cat "$tmp/out")"
! grep -qE 'hidden|example\.com|idle|long ago' "$tmp/out" || fail "too much: $(cat "$tmp/out")"
trouble 48; grep -q 'long ago' "$tmp/out" || fail "hours: $(cat "$tmp/out")"
! "$worker" cloud-trouble x > /dev/null 2>&1 || fail "a wrong number of hours is taken"
echo "ok: one look shows what went wrong"

# 6. Five of one account lost within minutes are one event; four are not, and an old lost record says what is known of it.
rm -rf "$cloud"; mkdir -p "$cloud"
for i in 1 2 3 4 5 6; do end "0101-110000-m-000$i" lost "silent for $i minutes" "config=$tmp/work/claude"; done
for i in 1 2 3 4; do end "0101-110000-f-000$i" lost "gone away" "config=$tmp/other/claude"; done
trouble
[[ $(wc -l < "$tmp/out") == 2 ]] && grep -qE '^6  work .*lost within 15 minutes of each other, one event; most say: silent for N minutes$' "$tmp/out" && grep -qE '^4  other .*  gone away$' "$tmp/out" || fail "event: $(cat "$tmp/out")"
o=0101-110000-old-0009; job "$o"; echo lost > "$cloud/$o/state"
printf 'is=session_01%s x y\nlooked=%s\nstill=600\nbegan=%s\nstuck=0\n' "$o" "$(date +%s)" "$((now - 900))" > "$cloud/$o/beat"
lib reason_of "$o"; [[ $(why "$o") == "nothing was noted when it was given up [last sign 10 minutes ago]" ]] || fail "old: $(why "$o")"
n=0101-110000-blank-0010; job "$n" lean=0 session=; echo lost > "$cloud/$n/state"; lib reason_of "$n"; [[ $(why "$n") == "no session or answer was recorded" ]] || fail "blank: $(why "$n")"
echo "ok: many at once are one event, and what is known is said"

# A fetch is evidence even when the last look failed. A message saying there was no answer is not.
for file in answer.md patch; do
  job "$n"; echo lost > "$cloud/$n/state"; echo work > "$cloud/$n/$file"
  [[ $(lib refresh "$n") == failed && $(why "$n") == "has work, take it"* ]] || fail "$file was lost"
  rm "$cloud/$n/$file"
done
echo lost > "$cloud/$n/state"; echo "(no answer came back)" > "$cloud/$n/answer.md"
[[ $(lib refresh "$n") == lost ]] || fail "a missing answer counted as work"

# 5. Quick with many jobs.
rm -rf "$cloud"; mkdir -p "$cloud"
for i in $(seq 1000 2999); do mkdir "$cloud/0101-100000-n-$i"; echo lost > "$cloud/0101-100000-n-$i/state"; echo "silent for $i minutes" > "$cloud/0101-100000-n-$i/why"; : > "$cloud/0101-100000-n-$i/job"; done
start=$SECONDS; trouble; (( SECONDS - start < 10 )) || fail "slow: $((SECONDS - start)) s"
grep -q '^2000  .claude .*one event; most say: silent for N minutes$' "$tmp/out" || fail "many: $(head -n 3 "$tmp/out")"
echo "ok: quick with 2000 jobs"
