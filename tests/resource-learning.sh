#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
record_attempt() {
  local peak=500 ATTEMPT_CODE=$1 ATTEMPT_REASON=$2 HELPERS=$PWD/bin FCC_HOME=$tmp ram_kind=free
  adaptive_ram() { return 0; }
  source <(sed -n '/^  if (( peak > 0 /,/^  fi$/p' bin/fcc-worker)
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
record_attempt 1 failed
record_attempt 0 denied
[[ ! -e $tmp/.ram-peaks-free ]]
record_attempt 0 ""
[[ $(cat "$tmp/.ram-peaks-free") == 500 ]]
rm "$tmp/.ram-peaks-free"
export FCC_PROC=$tmp/proc
run() { python3 -I bin/fcc_resources.py "$@"; }
estimate() {
  python3 -I -c 'import runpy,sys; print(runpy.run_path("bin/fcc_resources.py")["estimate"](*sys.argv[1:]))' "$tmp" "$1"
}
stub() { # pid group mib [command name]
  mkdir -p "$FCC_PROC/$1"
  echo "$1 (${4:-job}) S 1 $2 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 $(($3 * 1048576 / $(getconf PAGESIZE))) 0" > "$FCC_PROC/$1/stat"
}

# sample: sums the group, keeps the larger maximum, tolerates bad input
[[ $(run sample "$tmp" free 100 0) == 0 ]] # no proc at all
stub 100 100 300
stub 101 100 200 'a) b (c'
stub 200 200 900
mkdir -p "$FCC_PROC/102" "$FCC_PROC/self"
echo garbage > "$FCC_PROC/102/stat"
[[ $(run sample "$tmp" free 100 0) == 500 ]]
[[ $(run sample "$tmp" free 101 700) == 700 ]]
[[ $(run sample "$tmp" free nope junk) == 0 ]]
[[ $(run sample "$tmp" free 999 40) == 40 ]]
rm -r "$FCC_PROC/100"
[[ $(run sample "$tmp" free 100 0) == 200 ]] # leader gone, group alive

stub 4000000 4000000 7
[[ $(run sample "$tmp" free 4000000 0) == 7 ]]

# learning
[[ $(estimate claude) == 1024 ]]
run record "$tmp" claude 0
run record "$tmp" claude junk
[[ ! -e $tmp/.ram-peaks-claude ]]
run record "$tmp" claude 100
[[ $(estimate claude) == 1024 ]] # one small job is not enough to lower it
run record "$tmp" claude 2000
[[ $(estimate claude) == 2500 ]]
echo 'MemAvailable: 8192000 kB' > "$tmp/mem"
echo 20000 > "$tmp/disk"
export FCC_PROC_MEMINFO=$tmp/mem FCC_PROC_PRESSURE=$tmp/no-psi FCC_PROC_DISK=$tmp/disk
admit() { FCC_RAM_KIND=$1 python3 -I bin/fcc_ram.py "$tmp" check 3072; }
[[ $(admit claude) == *hold* && -z $(admit free) ]]
touch -d '2 hours ago' "$tmp/.ram-peaks-claude"
[[ $(estimate claude) == 1024 ]]
[[ $(estimate codex) == 1024 ]]
for _ in {1..20}; do run record "$tmp" claude 400 & done
wait
[[ $(wc -l < "$tmp/.ram-peaks-claude") == 20 ]] # bounded, the old high peak is gone
[[ $(estimate claude) == 500 ]]
for i in {1..12}; do run record "$tmp" codex "$i" & done
wait
[[ $(sort -n "$tmp/.ram-peaks-codex" | tr '\n' ' ') == "1 2 3 4 5 6 7 8 9 10 11 12 " ]]
[[ $(estimate codex) == 256 ]]
[[ $(stat -c %a "$tmp/.ram-peaks-codex") == 600 ]]

# damaged and hostile storage
printf 'x\n-5\n\377\n99999999999\n' > "$tmp/.ram-peaks-free"
[[ $(estimate free) == 1024 ]]
rm "$tmp/.ram-peaks-free"
mkfifo "$tmp/.ram-peaks-free"
[[ $(estimate free) == 1024 ]]
rm "$tmp/.ram-peaks-free"
echo 5000 > "$tmp/other"
ln -s "$tmp/other" "$tmp/.ram-peaks-free"
[[ $(estimate free) == 1024 ]]
run record "$tmp" free 300
[[ ! -L $tmp/.ram-peaks-free && $(cat "$tmp/other") == 5000 ]]

# errors
code=0; run record "$tmp/missing" free 5 || code=$?
[[ $code == 1 ]]
code=0; run record "$tmp" ../x 5 2>/dev/null || code=$?
[[ $code == 2 ]]
echo ok
