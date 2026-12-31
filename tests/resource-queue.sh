#!/usr/bin/env bash
# CPU admission and polling of local workers. Fake clock, fake load, no model and no real sleeping,
# except the end to end run at the bottom.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'FCC_WORKER_DIR="$tmp/e2e" "$worker" stop all >/dev/null 2>&1 || :; rm -rf -- "$tmp"' EXIT
unset TMUX TMUX_PANE FCC_HOME FCC_FLOW_MAX FCC_LOAD_WAIT_MAX FCC_MAX_LOAD_PER_CPU
fail() { echo "FAIL: $*" >&2; exit 1; }

# host_busy stands on its own: decimal limits work, and a zero in any spelling turns it off.
(
  source <(sed -n '/^host_busy() {/,/^}/p' "$worker")
  export FCC_PROC_LOADAVG=$tmp/load FCC_NPROC=4
  echo '6.4 0 0' > "$tmp/load"
  FCC_MAX_LOAD_PER_CPU=1.5 host_busy || fail '1.6 per CPU is above 1.5'
  ! FCC_MAX_LOAD_PER_CPU=1.7 host_busy || fail '1.6 per CPU is below 1.7'
  for off in 0 0.0; do ! FCC_MAX_LOAD_PER_CPU=$off host_busy || fail "limit $off is off"; done
)

export ROOT=$tmp/jobs HELPERS=$tmp FCC_ROUTE_ID=local route_home=$tmp/route
export FCC_PROC_LOADAVG=$tmp/load FCC_NPROC=1 FCC_MIN_FREE_MB=0
source <(sed -n '/^meta_get() {/,/^# UI language:/p' "$worker")

# The clock moves only when something sleeps. `at` runs a command once the clock reaches a second.
NOW=1000
date() { echo "$NOW"; }
sleep() { NOW=$((NOW + $1)); [[ -z $AT ]] || (( NOW < 1000 + AT )) || { eval "$THEN"; AT=""; }; }
at() { AT=$1 THEN=$2; }
# When each look at the host happened, in seconds since the start.
eval "real_$(declare -f host_busy)"
host_busy() { echo $((NOW - 1000)) >> "$tmp/looks"; real_host_busy; }
looks() { tr '\n' ' ' < "$tmp/looks"; }
max_workers() { echo 2; }
provider_caps() { echo a=2; }
is_running() { return 1; }
load() { echo "$1 0 0" > "$tmp/load"; }

# new [adaptive]: a fresh pinned job, clock at zero.
new() {
  rm -rf "$ROOT" "$tmp/home" "$tmp/looks"; mkdir -p "$ROOT/job" "$tmp/home"
  [[ ${1:-} != adaptive ]] || touch "$tmp/home/adaptive-memory"
  export FCC_HOME=$tmp/home
  printf 'model=a/one\npinned=1\n' > "$ROOT/job/meta"
  NOW=1000 AT="" MEM_SINCE="" MEM_WAITED=""; load 9
}
run() { rc=0; "$@" "$ROOT/job" || rc=$?; }
lines() { grep -c "^$1=$2" "$ROOT/job/meta" || :; }

for path in mem_wait claim_slot; do
  # Timeout: never starts, says why, writes each note once, and the pauses back off to 15 s.
  new adaptive; FCC_LOAD_WAIT_MAX=60 run "$path"
  [[ $rc == 75 && ! -e $ROOT/job/active && ! -e $ROOT/job/queued ]] || fail "$path: expiry gave $rc"
  [[ $(looks) == '0 3 9 21 36 51 60 ' ]] || fail "$path: looked at $(looks)"
  [[ $(lines waiting_reason host-load) == 2 && $(lines waiting_reason "$LOAD_HELD") == 1 ]] || fail "$path: waiting notes"
  [[ $(lines reason 'not started: host load') == 1 && $(grep -c . "$ROOT/job/stderr.log") == 1 ]] || fail "$path: reason"
  ! grep -q 'starting anyway' "$ROOT/job/meta" || fail "$path: started anyway"

  # A leading zero is a decimal number of seconds.
  new adaptive; FCC_LOAD_WAIT_MAX=09 run "$path"
  [[ $rc == 75 && $NOW == 1009 ]] || fail "$path: 09 s gave $rc after $((NOW - 1000))"

  # Recovery, with no time limit: starts, and the note is cleared.
  new adaptive; at 100 'load 0'; FCC_LOAD_WAIT_MAX=0 run "$path"
  [[ $rc == 0 && ! -e $ROOT/job/queued && -z $(meta_get "$ROOT/job" waiting_reason) ]] || fail "$path: recovery gave $rc"
  (( NOW <= 1115 )) || fail "$path: noticed recovery late"

  # Stop during a long pause ends the wait within a second.
  new adaptive; at 25 'touch "$ROOT/job/ctl.stop"'; run "$path"
  [[ $rc == 130 && $NOW == 1025 && ! -e $ROOT/job/active && ! -e $ROOT/job/queued ]] || fail "$path: stop gave $rc at $((NOW - 1000))"

  # Opted out of the load gate.
  new adaptive; FCC_MAX_LOAD_PER_CPU=0 run "$path"
  [[ $rc == 0 && $NOW == 1000 ]] || fail "$path: opt out gave $rc"

  # Waiting for memory backs off the same way, keeps its own limit and answers a stop.
  new adaptive; load 0
  : > "$tmp/memory-looks"
  ram_guard() { echo $((NOW - 1000)) >> "$tmp/memory-looks"; echo 'low memory: hold'; }
  FCC_MIN_FREE_MB=1 FCC_LOAD_WAIT_MAX=40 run "$path"
  [[ $rc == 75 && ! -e $ROOT/job/active && ! -e $ROOT/job/queued ]] || fail "$path: memory expiry gave $rc"
  [[ $(tr '\n' ' ' < "$tmp/memory-looks") == '0 3 9 21 36 40 ' ]] || fail "$path: memory looks $(cat "$tmp/memory-looks")"
  [[ $(lines waiting_reason 'low memory') == 1 ]] || fail "$path: memory note written twice"
  new adaptive; load 0; at 25 'touch "$ROOT/job/ctl.stop"'; FCC_MIN_FREE_MB=1 run "$path"
  [[ $rc == 130 && $NOW == 1025 ]] || fail "$path: stop on memory gave $rc at $((NOW - 1000))"
  # Pressure can rise between the initial check and the locked reservation.
  new adaptive; load 0; at 45 'touch "$ROOT/job/ctl.stop"'
  : > "$tmp/reservations"
  ram_guard() {
    [[ $1 == start ]] || return 0
    echo $((NOW - 1000)) >> "$tmp/reservations"
    echo 'low memory: hold'
  }
  FCC_MIN_FREE_MB=1 FCC_LOAD_WAIT_MAX=40 run "$path"
  [[ $rc == 75 && ! -e $ROOT/job/active ]] || fail "$path: repeated reservation veto gave $rc"
  [[ $(tr '\n' ' ' < "$tmp/reservations") == '0 3 9 21 36 40 ' ]] || fail "$path: reservation polling"
  unset -f ram_guard
  source <(sed -n '/^ram_guard() {/,/^}/p' "$worker")
done

# Waiting for a full provider remains cancellable between admission checks.
(
  new adaptive; load 0; at 1 'touch "$ROOT/job/ctl.stop"'
  provider_caps() { echo a=0; }
  run claim_slot
  [[ $rc == 130 && $NOW == 1001 ]] || fail "stop during provider contention: $rc at $NOW"
)

# A hung tmux cannot hold the queue.
printf '#!/bin/sh\nexec /bin/sleep 30\n' > "$tmp/tmux"; chmod +x "$tmp/tmux"
SECONDS=0 rc=0; PATH="$tmp:$PATH" bounded_tmux list-clients || rc=$?
[[ $rc == 124 ]] && (( SECONDS < 10 )) || fail "tmux call was not bounded: $rc after $SECONDS s"
rm "$tmp/tmux"
printf '#!/bin/sh\ntrap "" TERM\nexec /bin/sleep 30\n' > "$tmp/tmux"; chmod +x "$tmp/tmux"
SECONDS=0 rc=0; PATH="$tmp:$PATH" bounded_tmux list-clients || rc=$?
[[ $rc == 137 ]] && (( SECONDS < 10 )) || fail "stubborn tmux was not killed: $rc after $SECONDS s"
rm "$tmp/tmux"

# A takeover ends a free worker's pause at once.
new adaptive; at 25 'touch "$ROOT/job/ctl.takeover"'; run claim_slot
[[ $rc == 0 && $NOW == 1025 && ! -e $ROOT/job/active ]] || fail "takeover gave $rc at $((NOW - 1000))"

# Without the marker nothing changes: 3 s pauses, start anyway after the limit, and an account
# start looks at the load only in a flow-max swarm.
new; FCC_LOAD_WAIT_MAX=12 run claim_slot
[[ $rc == 0 && -e $ROOT/job/active && $(looks) == '0 3 6 9 12 ' ]] || fail "default claim_slot: $rc, $(looks)"
[[ $(lines waiting_reason host-load) == 2 && $(lines waiting_reason 'host-load wait limit reached, starting anyway') == 1 ]] ||
  fail 'default notes'
new; FCC_FLOW_MAX=1 FCC_LOAD_WAIT_MAX=12 run mem_wait
[[ $rc == 0 && $(looks) == '0 3 6 9 12 ' ]] || fail "flow-max mem_wait: $rc, $(looks)"
new; run mem_wait
[[ $rc == 0 && $NOW == 1000 && ! -e $tmp/looks ]] || fail 'default mem_wait looked at the load'
unset -f date sleep

# End to end: a free worker and a paid one both end with 75, and `status` and `result` say why.
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR=$tmp/e2e FCC_BIN_DIR=$tmp FCC_HOME=$tmp/.fcc
export FCC_CLAUDE_BIN=$tmp/model FCC_DIAG_CACHE=$tmp/diag.json FCC_MAX_LOAD_PER_CPU=1 FCC_LOAD_WAIT_MAX=1
unset FCC_URL CODEX_THREAD_ID
mkdir -p "$FCC_HOME"; touch "$FCC_HOME/adaptive-memory"; echo '{}' > "$FCC_DIAG_CACHE"; load 99
ln -s /bin/true "$tmp/systemctl"; ln -s /bin/false "$tmp/systemd-run"; ln -s /bin/true "$tmp/tmux"
ln -s /bin/false "$tmp/fcc-serverstate"
printf '#!/bin/sh\ntouch "%s/started"\n' "$tmp" > "$tmp/model"; chmod +x "$tmp/model"
for lane in free paid; do
  model=(); [[ $lane == free ]] || model=(-m claude)
  id=$("$worker" run "${model[@]}" -n "held-$lane" -d "$tmp" 'say ok')
  w=$FCC_WORKER_DIR/$id
  for _ in {1..150}; do [[ ! -f $w/exit ]] || break; command sleep .2; done
  [[ -f $w/exit && $(cat "$w/exit") == 75 && ! -e $tmp/started ]] || fail "$lane: not held back ($(cat "$w/exit" 2>/dev/null))"
  "$worker" status | grep -F "$id" | grep -q 'host-load wait limit reached, not started' || fail "$lane: status"
  "$worker" result "$id" | grep -q 'not started: host load' || fail "$lane: result"
done
echo 'ok: resource queue'
