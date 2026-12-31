#!/usr/bin/env bash
# CPU load and active swapping hold back new starts under adaptive-memory. All /proc data is injected.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export FCC_PROC_MEMINFO=$tmp/mem FCC_PROC_PRESSURE=$tmp/no-psi FCC_PROC_DISK=$tmp/disk
export FCC_PROC_LOADAVG=$tmp/load FCC_PROC_VMSTAT=$tmp/vmstat FCC_NPROC=4
unset FCC_MAX_LOAD_PER_CPU FCC_GX_RESERVE_MB FCC_RAM_KIND
echo "MemAvailable: $((65536 * 1024)) kB" > "$tmp/mem"
echo 1000000 > "$tmp/disk"
page=$(getconf PAGESIZE)
mib=$((1048576 / page))  # pages in one MiB

guard() { python3 -I bin/fcc_ram.py "$tmp" "$1" 3072; }
load() { echo "$1 0.00 0.00 1/100 1" > "$tmp/load"; }
vmstat() { printf 'pgpgin 5\npswpin %s\npswpout %s\n' "$1" "$2" > "$tmp/vmstat"; }
# Earlier swap sample: seconds ago, pswpin, pswpout.
sample() {
  python3 -c 'import sys, time; print(time.monotonic() - float(sys.argv[1]), *sys.argv[2:])' "$@" > "$tmp/.swap-samples"
}
fresh() { rm -f "$tmp"/.ram-* "$tmp"/.swap-samples; load 0; vmstat 0 0; }
is() {  # expected pattern, actual, label
  # shellcheck disable=SC2053
  [[ $2 == $1 ]] || { echo "FAIL: $3: got '$2'"; exit 1; }
}

fresh
is "" "$(guard check)" "idle host admits"

# CPU: above 2.5 per CPU holds, at the limit admits.
load 10.0; is "" "$(guard check)" "load at the limit"
load 10.1
is "low memory: CPU hold*" "$(guard check)" "cpu check"
is "low memory: CPU hold*" "$(guard start)" "cpu start"
[[ ! -s $tmp/.ram-starts ]] || { echo "FAIL: held start was booked"; exit 1; }
is "CPU hold *" "$(guard status)" "cpu status"
is "" "$(FCC_MAX_LOAD_PER_CPU=0 guard check)" "opt out"
is "" "$(FCC_MAX_LOAD_PER_CPU=3 guard check)" "raised limit"
is "" "$(FCC_NPROC=8 guard check)" "more CPUs"
for bad in nan -1 junk; do
  is "low memory: CPU hold*" "$(FCC_MAX_LOAD_PER_CPU=$bad guard check)" "limit '$bad' means default"
done
for bad in "" junk nan; do
  echo "$bad" > "$tmp/load"; is "" "$(guard check)" "unreadable load '$bad'"
done
rm "$tmp/load"; is "" "$(guard check)" "missing load"

# Swap: only recent movement counts.
fresh; vmstat 900000 900000
is "" "$(guard check)" "used swap with no earlier sample"
fresh; sample 10 0 0; vmstat $((20 * mib)) 0
is "low memory: swap hold*" "$(guard check)" "swap in"
fresh; sample 10 -9999999 0
is "" "$(guard check)" "negative swap baseline is invalid"
sample 10 0 0; vmstat 0 $((20 * mib))
is "low memory: swap hold*" "$(guard start)" "swap out"
sample 10 0 0; is "swap hold *" "$(guard status)" "swap status"
is "low memory: swap hold*" "$(FCC_MAX_LOAD_PER_CPU=0 guard check)" "CPU opt out keeps swap hold"
sample 10 0 0; vmstat $((5 * mib)) 0
is "" "$(guard check)" "slow swapping"
sample 10 900000 900000; vmstat 900000 900000
is "" "$(guard check)" "occupied but idle swap"
sample 60 0 0; vmstat $((900 * mib)) 0
is "" "$(guard check)" "stale sample"
sample -60 0 0
is "" "$(guard check)" "sample from the future"
sample 10 $((999999 * mib)) 0; vmstat $((20 * mib)) 0
is "" "$(guard check)" "counter reset"
read -r _ read_in _ < "$tmp/.swap-samples"
is "$((20 * mib))" "$read_in" "reset replaces the baseline"

# The first call leaves the baseline the next one measures from, and quick calls keep it.
fresh; guard check > /dev/null; guard check > /dev/null
is 1 "$(wc -l < "$tmp/.swap-samples")" "one sample per second"
sleep 2.1; vmstat $((20 * mib)) 0
is "low memory: swap hold*" "$(guard check)" "measured from own sample"

# Missing or broken data never holds.
fresh; sample 10 0 0; echo "pswpin 999999999" > "$tmp/vmstat"
is "" "$(guard check)" "half a vmstat"
rm "$tmp/vmstat"; is "" "$(guard check)" "missing vmstat"
vmstat $((20 * mib)) 0; echo garbage > "$tmp/.swap-samples"
is "" "$(guard check)" "broken state file"
head -c 70000 /dev/zero | tr '\0' 1 > "$tmp/.swap-samples"
is "" "$(guard check)" "oversized state file"
[[ $(wc -c < "$tmp/.swap-samples") -lt 200 ]] || { echo "FAIL: oversized state kept"; exit 1; }

# GX reserve still counts.
fresh
is "low memory: hold*" "$(FCC_GX_RESERVE_MB=65536 guard check)" "GX reserve"

# A synthetic meminfo alone never reads the live load or swap counters.
python3 -I - "$tmp" <<'PY'
import os, runpy, sys
from pathlib import Path
os.environ.pop("FCC_PROC_LOADAVG"); os.environ.pop("FCC_PROC_VMSTAT")
live = runpy.run_path("bin/fcc_ram.py")["live"]
assert live("FCC_PROC_LOADAVG", "/proc/loadavg") is None
assert live("FCC_PROC_VMSTAT", "/proc/vmstat") is None
del os.environ["FCC_PROC_MEMINFO"]
assert live("FCC_PROC_LOADAVG", "/proc/loadavg")
PY

mkfifo "$tmp/pipe"
FCC_PROC_VMSTAT=$tmp/pipe FCC_PROC_LOADAVG=$tmp/pipe timeout 5 python3 -I bin/fcc_ram.py "$tmp" status 3072 >/dev/null
echo "resource-pressure: ok"
