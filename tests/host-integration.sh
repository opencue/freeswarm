#!/usr/bin/env bash
# Two FCC windows on one machine must see the same last-minute CPU veto.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export FCC_HOME=$tmp FCC_NPROC=4 FCC_MAX_LOAD_PER_CPU=2.5 FCC_GX_RESERVE_MB=0
export FCC_PROC_LOADAVG=$tmp/load FCC_PROC_MEMINFO=$tmp/mem FCC_PROC_DISK=$tmp/disk
export FCC_PROC_PRESSURE=$tmp/psi FCC_PROC_VMSTAT=$tmp/vmstat FCC_MIN_FREE_MB=3072
touch "$tmp/adaptive-memory"
echo 'MemAvailable: 33554432 kB' > "$tmp/mem"
echo 50000 > "$tmp/disk"
echo 'full avg10=0.00' > "$tmp/psi"
printf 'pswpin 0\npswpout 0\n' > "$tmp/vmstat"
HELPERS=$PWD/bin
source <(sed -n '/^ram_guard() {/,/^}/p' bin/fcc-worker)
echo '1.00 1.00 1.00 1/100 1' > "$tmp/load"
[[ -z $(FCC_RAM_KIND=free ram_guard check) ]]
echo '12.00 1.00 1.00 1/100 1' > "$tmp/load"
for engine in free codex claude; do
  why=$(FCC_RAM_KIND=$engine ram_guard start)
  [[ $why == *"CPU hold"* && ! -s $tmp/.ram-starts ]]
done
echo '1.00 1.00 1.00 1/100 1' > "$tmp/load"
[[ -z $(FCC_RAM_KIND=codex ram_guard start) && -s $tmp/.ram-starts ]]
[[ $(FCC_RAM_KIND=claude ram_guard status) == *"1G booked"* ]]
