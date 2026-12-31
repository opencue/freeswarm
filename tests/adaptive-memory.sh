#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export FCC_HOME=$tmp FCC_PROC_MEMINFO=$tmp/mem FCC_PROC_PRESSURE=$tmp/psi
touch "$tmp/adaptive-memory"
mem() { echo "MemAvailable: $(($1 * 1024)) kB" > "$tmp/mem"; }
guard() { python3 -I bin/fcc_ram.py "$tmp" "$@" 3072; }
mem 5000
[[ $(guard check) == *hold* ]]
mem 3500
[[ $(guard check) == *critical* ]]
mem 16000
echo 'full avg10=6.00 avg60=0.00 avg300=0.00 total=1' > "$tmp/psi"
[[ $(guard check) == *PSI* ]]
echo 'full avg10=0.00 avg60=0.00 avg300=0.00 total=1' > "$tmp/psi"
[[ -z $(guard check) ]]
mem 7500
for i in 1 2 3; do guard start > "$tmp/out$i" & done
wait
[[ $(grep -l 'low memory' "$tmp"/out* | wc -l) == 2 ]]
[[ $(guard status) == *'1G'* ]]
mem 17000
[[ -z $(guard check) ]]
mem 9500
[[ $(guard status) == *gradual* ]]
export ROOT=$tmp/workers HELPERS=$PWD/bin FCC_WORKER_DIR=$tmp/workers
mkdir -p "$ROOT/job"
echo model=local > "$ROOT/job/meta"
source <(sed -n '/^meta_get() {/,/^# UI language:/p; /^room_here() {/,/^}/p' bin/fcc-worker)
mem 5000
if room_here 0 || mem_step "$ROOT/job" || mem_start; then exit 1; fi
grep -q 'low memory: hold' "$ROOT/job/meta"
mem 16000
room_here 0
mem_step "$ROOT/job"
mem_start
echo 99999999 > "$ROOT/job/pid"
echo $$ > "$ROOT/job/child"
echo sample > "$ROOT/job/prompt.txt"
status=$(bin/fcc-worker status)
[[ $status == *"possible orphan PID/PGID $$"* ]]
kill -0 $$
python3 -I - <<'PY'
from pathlib import Path
path = Path("bin/claude-fcc-hud")
src = path.read_text().split("def ram_summary():", 1)[1].split("def capacity_line", 1)[0]
import os, re
FCC_HOME = Path(os.environ["FCC_HOME"])
__file__ = str(path)
exec("def ram_summary():" + src)
assert "PSI" in ram_summary()
PY
echo 'ok: adaptive pressure, shared start reservations and recovery'
