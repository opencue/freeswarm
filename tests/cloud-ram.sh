#!/usr/bin/env bash
# When a test machine takes one more test: the part of its script that decides, with files made up here instead of /proc and
# /sys/fs/cgroup, and the loop around it with a made-up GitHub. No network, no model, no cloud.
set -uo pipefail
bin=$(realpath "$(dirname "$0")/../bin/fcc-cloud")
tmp=$(mktemp -d) || exit 1
trap 'rm -rf -- "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
sed -n '/^# MEMORY:/,/^# END OF MEMORY$/p' "$bin" > "$tmp/memory"
sed -n '/^# END OF MEMORY$/,/^SCRIPT$/p' "$bin" | sed '$d' > "$tmp/loop"
grep -q '^admit()' "$tmp/memory" && grep -q '^while :; do$' "$tmp/loop" || fail "the script of the machine has no such part"
base=$tmp/jobs home=$tmp/home per=5; mkdir "$home"
declare -A jobs
# shellcheck disable=SC1091
. "$tmp/memory"
proc=$tmp/proc cgroups=$tmp/cg
G=1073741824

fresh() {  # a machine with 16 GB free, no cgroup v2, nothing running
  rm -rf "$proc" "$cgroups"; mkdir -p "$proc/pressure" "$cgroups"; group= killed="" per=5
  processors=8 jobs=() key=() peak=() now=() top=() looks=() hit=()
  free_mb 16000
}
free_mb() { echo "MemAvailable: $(($1 * 1024)) kB" > "$proc/meminfo"; }
process() {  # PID PARENT RSS-MB HIGHEST-MB
  mkdir -p "$proc/$1"; printf 'Name:\tx\nPid:\t%s\nPPid:\t%s\nVmHWM:\t%s kB\nVmRSS:\t%s kB\n' "$1" "$2" $(($4 * 1024)) $(($3 * 1024)) > "$proc/$1/status"
}
running() { jobs[$1]=$2 key[$1]=$3; process "$2" 1 "${4:-1}" "${5:-${4:-1}}"; }   # TEST PID COMMAND [RSS HIGHEST]
says() {  # 0|1 REASON WHAT
  local rc=0
  admit new || rc=$?
  [[ $rc == "$1" && $note == *" reason=$2" && $(cat "$home/memory") == "$note" ]] || fail "$3: $rc $note"
}

# Nothing is known: the old rule, more than 4500 MiB free.
fresh; key[new]=n; free_mb 100; says 0 alone "the first test always runs"
# Beside an unmeasured one that is still small (2 MiB), reserve its full remaining growth: 4500 + 4498.
running a 100 x; free_mb 4501; says 1 held-memory "an unmeasured one will still grow"
free_mb 8998; says 1 held-memory "exactly the reserve and that growth"
free_mb 8999; says 0 reserve "more than the reserve and that growth"
[[ $note == "headroom_mb=8999 need_mb=8998 psi=0 slots=5 reason=reserve" ]] || fail "note: $note"
process 100 1 4500 4500; free_mb 4500; says 1 held-memory "exactly the reserve"
free_mb 4501; says 0 reserve "a big one has grown already"
rm "$proc/meminfo"; says 1 held-unknown "no meminfo"
echo "MemAvailable: lots" > "$proc/meminfo"; says 1 held-unknown "a broken meminfo"

# Only when all commands are known, less than the reserve is enough; what the running ones will still take counts.
fresh; key[new]=n; running a 100 x 300; peak[n]=1000 peak[x]=1000   # each 1762, a has 301 of it
free_mb 3223; says 1 held-memory "too little for both"
free_mb 3224; says 0 measured "enough for both"
[[ $note == *" need_mb=3223 "* ]] || fail "need: $note"
running b 200 unseen; free_mb 4500; says 1 held-memory "an unknown one runs"
unset 'jobs[b]'; rm -r "$proc/200"; peak[n]=8000; free_mb 11000; says 1 held-memory "a big one needs more than the reserve"
unset 'peak[n]'; free_mb 5900; says 1 held-memory "the unknown one beside one that still grows"

# A small measured peak may have missed short processes: never taken as less than the floor.
fresh; key[new]=n; running a 100 x; peak[n]=10 peak[x]=10
free_mb 2046; says 1 held-memory "exactly two floors"
free_mb 2047; says 0 measured "more than two floors"; [[ $note == *" need_mb=2046 "* ]] || fail "floor: $note"

fresh; running a 100 x; mkdir -p "$base/a"; echo yes > "$base/a/ready"
echo 1048576 > "$cgroups/memory.peak"
echo 10 > "$home/rss-a"
watch_jobs; watch_jobs; watch_jobs; learn a 0; [[ -z ${peak[x]:-} ]] || fail "learned from a wrapper alone"
# Learned from the whole tree of processes, by the highest use of each.
fresh; running a 100 x 10; process 101 100 200 900; process 102 101 50 50; process 300 1 7000 7000
echo 1048576 > "$cgroups/memory.peak"
watch_jobs; watch_jobs; watch_jobs
(( now[a] == 261 && top[a] == 961 )) || fail "tree: ${now[a]} ${top[a]}"
mv "$proc/100" "$tmp/missing"; watch_jobs
[[ -z ${now[a]:-} ]] || fail "credited stale RSS"
key[new]=n; peak[n]=10 peak[x]=10; says 1 held-unknown "no current sample"
unset 'peak[x]'
mv "$tmp/missing" "$proc/100"
echo 900 > "$home/rss-a"
learn a 1; [[ -z ${peak[x]:-} ]] || fail "learned from a test that failed"
echo 900 > "$home/rss-a"
watch_jobs; learn a 0; [[ -z ${peak[x]:-} ]] || fail "learned from one look"
echo 900 > "$home/rss-a"
watch_jobs; watch_jobs; watch_jobs; learn a 0; [[ ${peak[x]} == 961 ]] || fail "not learned: ${peak[x]:-}"
echo 10 > "$home/rss-a"
process 101 100 10 10; watch_jobs; watch_jobs; watch_jobs; learn a 0; [[ ${peak[x]} == 961 ]] || fail "a smaller run lowered it"
echo 5400 > "$home/rss-a"
watch_jobs; watch_jobs; watch_jobs; learn a 0; [[ ${peak[x]} == 5400 ]] || fail "missed a short-lived child"
process 101 100 6000 6000; watch_jobs; learn a 1; [[ ${peak[x]} == 6061 ]] || fail "a big failed run was not kept: ${peak[x]}"
echo $((8000 * 1048576)) > "$cgroups/memory.peak"
echo 100 > "$home/rss-a"
watch_jobs; learn a 0; [[ ${peak[x]} == 8001 ]] || fail "missed simultaneous children"

# cgroup v2: each group above limits too, files read once count as free, `max` is no limit.
fresh; key[new]=n; running a 100 x 3000; group=/s/t; mkdir -p "$cgroups$group"
echo max > "$cgroups/s/t/memory.max"; echo 5 > "$cgroups/s/t/memory.current"; echo "max 100000" > "$cgroups/s/t/cpu.max"
says 0 reserve "no limit"; [[ $note == "headroom_mb=16000 "*" slots=5 "* ]] || fail "unlimited: $note"
echo $((8 * G)) > "$cgroups/s/memory.max"; echo $((6 * G)) > "$cgroups/s/memory.current"
says 1 held-memory "the limit of the group above"; [[ $note == "headroom_mb=2048 "* ]] || fail "limit: $note"
printf 'anon 1\ninactive_file %s\n' $((5 * G)) > "$cgroups/s/memory.stat"
says 0 reserve "with the files"; [[ $note == "headroom_mb=7168 "* ]] || fail "files: $note"
free_mb 4000; says 1 held-memory "the machine has less than the group"
free_mb 16000; echo 4096 > "$cgroups/s/t/memory.max"; echo 9999999 > "$cgroups/s/t/memory.current"
says 1 held-memory "a tiny limit"; [[ $note == "headroom_mb=0 "* ]] || fail "tiny: $note"
echo 0 > "$cgroups/s/t/memory.max"; says 1 held-memory "a limit of nothing"
# A limit whose use cannot be read: never below the reserve.
rm -r "$cgroups/s/"*; rm -f "$cgroups"/s/t/*; mkdir -p "$cgroups/s/t"; peak[n]=100 peak[x]=100; free_mb 3000
says 0 measured "both small"
echo $((8 * G)) > "$cgroups/s/memory.max"; says 1 held-unknown "use unknown"
echo garbage > "$cgroups/s/memory.max"; says 1 held-unknown "limit unknown"
: > "$cgroups/s/memory.max"; says 1 held-unknown "an empty limit"
rm "$cgroups/s/memory.max"; mkdir "$cgroups/s/memory.max"; says 1 held-unknown "a limit that cannot be read"
rmdir "$cgroups/s/memory.max"; says 0 measured "no limit file at all"

# Processors: only ever fewer tests than the cap.
fresh; key[new]=n; running a 100 x
echo "50000 100000" > "$cgroups/cpu.max"; says 1 held-cpu "half a processor"
echo "100000 100000" > "$cgroups/cpu.max"; says 1 held-cpu "one processor already busy"
echo "400000 100000" > "$cgroups/cpu.max"; says 0 reserve "four processors"
[[ $note == *" slots=4 "* ]] || fail "processor quota: $note"
echo "6400000 100000" > "$cgroups/cpu.max"; says 0 reserve "many processors"; [[ $note == *" slots=5 "* ]] || fail "the cap was raised: $note"
echo "100000 0" > "$cgroups/cpu.max"; says 0 reserve "a broken cpu.max"
fresh; processors=4; running a 100 x; running b 200 y; running c 300 z
says 1 held-memory "four unknown tests would need 18 GB"
peak[x]=100 peak[y]=100 peak[z]=100
says 0 reserve "fourth slot on a 16 GB machine with no cgroup files"
running d 400 w; says 1 held-cpu "no fifth test on four processors"

# Each limit by itself: plenty of memory for the processors, plenty of processors for the reserve.
fresh; processors=4; free_mb 64000; for n in 1 2 3; do running "j$n" "${n}00" x; done
says 0 reserve "three on four processors"; running j4 400 x; says 1 held-cpu "processors alone"
fresh; processors=64; per=9; running a 100 x; running b 200 y; free_mb 13496; says 1 held-memory "reserve alone"
free_mb 13497; says 0 reserve "reserve met"

# Pressure, of the machine or the group.
fresh; key[new]=n; running a 100 x
printf 'some avg10=90.00 avg60=0.00\nfull avg10=4.99 avg60=9.00 avg300=0.00 total=1\n' > "$proc/pressure/memory"; says 0 reserve "little pressure"
echo 'full avg10=5.00 avg60=0.00 avg300=0.00 total=1' > "$cgroups/memory.pressure"; says 1 held-pressure "the group waits for memory"

# The kernel killed something: nothing joins those that were there, and their commands count as big from then on.
fresh; key[new]=n; running a 100 x; peak[x]=100 peak[n]=100
echo "oom_kill 3" > "$proc/vmstat"; says 0 measured "an old kill"
echo "oom_kill 1" > "$cgroups/memory.events"; says 1 held-oom "a new kill"; says 1 held-oom "it still runs"
learn a 1; unset 'jobs[a]'; rm -r "$proc/100"; [[ ${peak[x]} == 4500 && ${#hit[@]} == 0 ]] || fail "after a kill: ${peak[x]}"
running b 200 y; peak[y]=100; says 0 measured "the next ones"
echo "ok: when a test may start"

# The loop: three tests of one command that has to be seen first. With 3 GB free they go one by one, then two at a time.
cat > "$tmp/run" <<'RUN'
tmp=$1 host=1231-000000-host-abcd base=$1/base repo=r apart=yes life=100 idle=100 every=1000 per=2
home=$tmp/home own=x sent= count=0 last=0 start=0 beat=0
mkdir -p "$base" "$tmp/proc"; echo "MemAvailable: $((3000 * 1024)) kB" > "$tmp/proc/meminfo"
declare -A seen jobs
. "$tmp/memory"
proc=$tmp/proc cgroups=$tmp/none processors=4 group=
mkdir -p "$cgroups"; echo 1048576 > "$cgroups/memory.peak"
git() {   # ls-remote: the machine, and the tests that are asked for
  [[ ! -e $tmp/over/4 ]] || return 0
  printf 'aa\trefs/heads/fcc-cloud/%s\n' "$host"
  for n in 1 2 3 4; do printf 'bb\trefs/heads/fcc-cloud/1231-00000%s-test-000%s-abcd\n' "$n" "$n"; done
}
timeout() { shift; "$@"; }
pulse() { :; }
sleep() { command sleep .3; }   # the loop looks more often; the tests themselves take their time
prepare() {
  mkdir "$work" && printf '#!/usr/bin/env bash\nid=%q sha=%q cmd=%q secs=%q every=%q\n' "$id" "$RANDOM" $'echo secret\nid=1 sha=2' 9 30 > "$work/run.sh"
  cat >> "$work/run.sh" <<'JOB'
[[ $id =~ 00000([1-4]) ]]; n=${BASH_REMATCH[1]}
echo yes > ready
echo "$n $5" >> ../../starts; echo + >> ../../steps
if [ "$n" = 1 ]; then sleep 3; else sleep 7; fi
echo - >> ../../steps; mkdir -p ../../over; touch "../../over/$n"
JOB
}
# The real processes are small; only the free memory is made up.
cat() { if [[ $* == *status* ]]; then command cat /proc/[0-9]*/status; else command cat "$@"; fi; }
. "$tmp/loop"
RUN
timeout 90 bash "$tmp/run" "$tmp" > "$tmp/out" 2>&1 || fail "scheduler loop failed: $(cat "$tmp/out")"
[[ $(cut -c1 "$tmp/starts" | tr -d '\n') == 1234 ]] || fail "starts: $(cat "$tmp/starts" "$tmp/out")"
[[ $(head -n 3 "$tmp/steps" | tr -d '\n') == +-+ ]] || fail "a second test without the reserve: $(cat "$tmp/starts" "$tmp/steps")"
most=$(awk '{ n += $1 == "+" ? 1 : -1; if (n > m) m = n } END { print m }' "$tmp/steps")
[[ $most == 2 ]] || fail "$most at a time instead of 2: $(cat "$tmp/starts" "$tmp/out")"
grep -q 'reason=measured' "$tmp/starts" && ! grep -q secret "$tmp/starts" "$tmp/home/memory" || fail "note: $(cat "$tmp/starts")"
echo "ok: the loop learns, and keeps the cap"
