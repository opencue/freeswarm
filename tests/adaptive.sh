#!/usr/bin/env bash
# Offline scheduler decisions, with no provider calls.
set -euo pipefail
cd "$(dirname "$0")/.."
source <(sed -n '/^yield_slot() {/,/^}/p; /^task_class() {/,/^}/p; /^can_edit() {/p' bin/fcc-worker)
[[ $(task_class 'Fordíts németre' write) == translation ]]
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
sessions=(first first second)
yield_slot
yielded=1
if yield_slot; then exit 1; fi
yielded=0
sessions=(first second)
if yield_slot; then exit 1; fi
sessions=(first)
if phase=claude yield_slot; then exit 1; fi
touch "${waiting[0]}/exit"
if yield_slot; then exit 1; fi
