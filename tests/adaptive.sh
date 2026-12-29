#!/usr/bin/env bash
# Offline scheduler decisions, with no provider calls.
set -euo pipefail
cd "$(dirname "$0")/.."
source <(sed -n '/^yield_slot() {/,/^}/p; /^task_class() {/,/^}/p; /^can_edit() {/p' bin/fcc-worker)
[[ $(task_class 'Fordítsd le a szöveget németre' write) == translation ]]
[[ $(task_class 'Translate the parser from Python to Rust' write) == write ]]
[[ $(task_class 'Implement an i18n framework' write) == write ]]
[[ $(task_class 'debug race conditions' read) == debug ]]
[[ $(task_class 'review diff' read) == review ]]
[[ $(task_class 'change heading' write) == write ]]

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
w=$root/current
waiting=("$root/other")
mkdir "${waiting[0]}"
is_running() { [[ ! -e $1/exit ]]; }
meta_get() {
  case "$1:$2" in
    "$w:session") echo first ;;
    *:session) echo second ;;
    *:phase) echo "${phase:-fcc}" ;;
  esac
}
yielded=0
(
  source <(sed -n '/^startup_deadline() {/,/^}/p' bin/fcc-worker)
  worker_path=$root/fcc-worker
  meta_set() { printf '%s' "$3" >"$root/$2"; }
  for fixture in 'print("bad")' 'print(17); exit(1)' 'print(99)' 'import time; time.sleep(6); print(16)' 'print(18)'; do
    echo "$fixture" >"$root/fcc-learn"
    expected=25
    [[ $fixture != 'print(18)' ]] || expected=18
    echo stale >"$root/first_progress"
    [[ $(startup_deadline "$w" fixture) == "$expected" ]]
    [[ $(cat "$root/startup_limit") == "$expected" && ! -s $root/first_progress ]]
  done
)
plan_start=0
sessions=(first first second)
yield_slot
if plan_start=1 yield_slot; then exit 1; fi
yielded=1
if yield_slot; then exit 1; fi
yielded=0
sessions=(first second)
if yield_slot; then exit 1; fi
sessions=(first)
if phase=claude yield_slot; then exit 1; fi
touch "${waiting[0]}/exit"
if yield_slot; then exit 1; fi

meta_get() { [[ $2 != session ]] || echo first; }
is_queued() { [[ -e $1/queued && ! -e $1/exit ]]; }
sessions=()
rm "${waiting[0]}/exit"
touch "${waiting[0]}/"{queued,ctl.priority}
yield_slot
if yielded=1 yield_slot; then exit 1; fi
if plan_start=1 yield_slot; then exit 1; fi
touch "${waiting[0]}/ctl.stop"
if yield_slot; then exit 1; fi

# Exercise the same classifier used by the Codex flow dispatcher.
[[ $(bin/fcc-worker _flow_classify read <<< "find callers") == simple ]]
[[ $(bin/fcc-worker _flow_classify read <<< "debug a race condition") == quality ]]
[[ $(bin/fcc-worker _flow_classify write <<< "change a function") == quality ]]
[[ $(bin/fcc-worker _flow_classify write <<< "translate labels to German") == simple ]]
[[ $(bin/fcc-worker _flow_classify read <<< "review the landing page") == visual ]]
