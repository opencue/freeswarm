#!/usr/bin/env bash
# fcc-worker wait: ends when the jobs are over. Only their record files are read; fcc-worker and the sessions are fakes.
set -euo pipefail
here=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); sleeper=""; trap '[[ -z $sleeper ]] || kill "$sleeper" 2>/dev/null; rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_SESSION_ID=owner
unset FCC_HOME FCC_SERVER_POLL CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID
fail() { echo "FAIL: $*"; cat "$tmp/out" "$tmp/err" 2>/dev/null; exit 1; }
# The command beside a fake fcc-worker, which only counts the asks for the server.
mkdir -p "$tmp/bin" "$tmp/jobs/.server" "$tmp/jobs/.cloud" "$tmp/jobs/.checks"
cp "$here/fcc-wait" "$tmp/bin/"
printf '#!/bin/sh\necho "$*" >> "%s/asks"\n' "$tmp" > "$tmp/bin/fcc-worker"; chmod +x "$tmp/bin/fcc-worker"
sleep 120 & sleeper=$!
sleep 0 & dead=$!; wait "$dead"
job() {  # ID PID [EXIT [META]]
  mkdir -p "$tmp/jobs/$1"
  printf 'name=%s\nsession=owner\nkind=free\n%s\n' "${1#*-*-}" "${4:-}" > "$tmp/jobs/$1/meta"
  echo "$2" > "$tmp/jobs/$1/pid"
  [[ -z ${3:-} ]] || echo "$3" > "$tmp/jobs/$1/exit"
}
run() { code=0; timeout 60 python3 "$tmp/bin/fcc-wait" "$@" > "$tmp/out" 2> "$tmp/err" || code=$?; }
expect() { [[ $code == "$1" && $(cat "$tmp/out") == "$2" ]] || fail "$3 (exit $code)"; }

job 0101-000001-one "$dead" 0
job 0101-000002-two "$dead" 0
run 0101-000001-one 0101-000002-two
expect 0 $'0101-000001-one done\n0101-000002-two done' done
job 0101-000003-bad "$dead" 1
job 0101-000004-slow "$dead" 124
job 0101-000005-mem "$dead" 75 'waiting_reason=low memory, not started'
run 0101-000001-one 0101-000003-bad 0101-000004-slow 0101-000005-mem
expect 1 $'0101-000001-one done\n0101-000003-bad failed(1)\n0101-000004-slow timeout\n0101-000005-mem no-memory' failed
job 0101-000006-gone "$dead"
run 0101-000006-gone
expect 1 '0101-000006-gone lost' lost
run 0101-000001-one 0101-999999-none
expect 2 '' unknown
grep -q 0101-999999-none "$tmp/err" || fail "which job is unknown"
run ../jobs
expect 2 '' "a path is no job"
job 0101-000011-named-1a2b "$dead" 0 'name=named'
run named
expect 0 '0101-000011-named-1a2b done' "by name"
FCC_SESSION_ID=other run named
expect 2 '' "a name of another window"
job 0101-000007-run "$sleeper"
start=$SECONDS; run 0101-000007-run -t 2
expect 124 '0101-000007-run running' time-out
(( SECONDS - start < 10 )) || fail "time-out came late"
run 0101-000007-run 0101-000001-one --any
expect 0 $'0101-000007-run running\n0101-000001-one done' --any
run 0101-000007-run 0101-000003-bad --any
expect 1 $'0101-000007-run running\n0101-000003-bad failed(1)' "--any, a failed one"

# A job that ends while we wait; one just made has no pid yet and is not lost.
mkdir -p "$tmp/jobs/0101-000008-new"; printf 'kind=free\n' > "$tmp/jobs/0101-000008-new/meta"
( sleep 2.5; echo "$dead" > "$tmp/jobs/0101-000008-new/pid"; echo 0 > "$tmp/jobs/0101-000008-new/exit"; touch "$tmp/ended" ) &
run 0101-000008-new
expect 0 '0101-000008-new done' "ends while waiting"
[[ -e $tmp/ended ]] || fail "did not wait"
[[ ! -e $tmp/asks ]] || fail "asked the server without a server job"

# Cloud and server jobs: the record, or the launcher's state. The server is asked once, not at every look.
printf 'name=far\nsession=owner\nstate=queued\n' > "$tmp/jobs/.server/0101-000009-far-abcd"
( sleep 2.5; printf 'name=far\nsession=owner\nstate=done\n' > "$tmp/jobs/.server/0101-000009-far-abcd" ) &
run far
expect 0 '0101-000009-far-abcd done' "server job"
[[ $(cat "$tmp/asks") == _server_refresh ]] || fail "one ask for the server a minute"
printf 'state=running\n' > "$tmp/jobs/.server/0101-000010-cl-abcd"
mkdir -p "$tmp/jobs/.cloud/0101-000010-cl-abcd"; echo failed > "$tmp/jobs/.cloud/0101-000010-cl-abcd/state"
run 0101-000010-cl-abcd
expect 1 '0101-000010-cl-abcd failed' "cloud state"

# Waiting costs next to nothing.
python3 - "$tmp/bin/fcc-wait" <<'PY' || fail "too much CPU"
import resource, subprocess, sys
done = subprocess.run([sys.executable, sys.argv[1], "0101-000007-run", "-t", "20"], stdout=subprocess.DEVNULL)
used = resource.getrusage(resource.RUSAGE_CHILDREN)
cpu = used.ru_utime + used.ru_stime
print(f"CPU over 20 s of waiting: {cpu:.3f} s")
assert done.returncode == 124 and cpu < 0.3, (done.returncode, cpu)
PY

# Killed by its caller it leaves nothing behind.
python3 "$tmp/bin/fcc-wait" 0101-000007-run > "$tmp/out" 2> "$tmp/err" & waiter=$!
sleep 0.5; kill "$waiter"; code=0; wait "$waiter" || code=$?
[[ $code == 143 && ! -s $tmp/err ]] || fail "killed: $code"

# Through fcc-worker, as agents call it.
code=0; bash "$here/fcc-worker" wait 0101-000001-one > "$tmp/out" 2> "$tmp/err" || code=$?
expect 0 '0101-000001-one done' "fcc-worker wait"
grep -q 'fcc-swarm-page fcc-asks fcc-wait)' "$here/../scripts/commands.sh" || fail "not installed"
echo "ok: done, failed, lost, unknown, time-out, --any, cheap"
