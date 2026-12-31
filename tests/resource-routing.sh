#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ROOT=$tmp FCC_HOME=$tmp TMUX=stub
touch "$tmp/adaptive-memory"
mkdir "$tmp/one" "$tmp/two"
w=$tmp/one
waiting=("$tmp/two")
sessions=()
yielded=0
printf 'session=first\npane=%%1\n' > "$w/meta"
printf 'session=second\npane=%%2\n' > "$tmp/two/meta"
source <(sed -n '/^meta_get() {/,/^# UI language:/p' bin/fcc-worker)
is_queued() { return 0; }
tmux() { printf '20 %%2\n10 %%1\n'; }
yield_slot
yielded=1
if yield_slot; then exit 1; fi
yielded=0
touch "$w/ctl.priority"
if yield_slot; then exit 1; fi
rm "$w/ctl.priority"
tmux() { printf '20 %%2\n30 %%1\n'; }
if yield_slot; then exit 1; fi
echo 'ok: an active tmux pane gets at most one turn, never over manual priority'
