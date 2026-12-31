#!/usr/bin/env bash
# Whose work a HUD shows: a job another window had repaired, who started work of nobody, and the offer of jobs whose window
# closed. Only records in a folder: no Claude, no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR=$bin FCC_LANG=en FCC_GALLERY=off FCC_SERVER_POLL=9999 GIT_CONFIG_GLOBAL="$tmp/gitconfig"
export NO_COLOR=1 COLUMNS=160 LC_ALL=C.UTF-8 XDG_STATE_HOME="$tmp/state"
unset FCC_HOME FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID TMUX TMUX_PANE FCC_HUD_ALL FCC_HUD_ROWS FCC_HUD_STEPS FCC_SOURCE FCC_HUD_FORCE_ALIVE
printf '[user]\n name = t\n email = t@t\n' > "$tmp/gitconfig"
list=$tmp/jobs/.server cloud=$tmp/jobs/.cloud beats=$tmp/jobs/.windows; mkdir -p "$list" "$cloud/.waits" "$beats"; touch "$list/.asked"
printf '#!/bin/sh\n' > "$tmp/claude"; chmod +x "$tmp/claude"; export FCC_CLAUDE_BIN="$tmp/claude"   # a swarm wants one; none is started
fail() { echo "FAIL: $*"; exit 1; }
hud() { printf '{"session_id":"%s","workspace":{"current_dir":"%s"}}' "$1" "${2:-}" | "$bin/claude-fcc-hud"; }   # WINDOW [FOLDER]
top() { FCC_HUD_ALL=1 hud '*'; }
beat() { touch -d "$2 seconds ago" "$beats/$(printf %s "$1" | sha256sum | cut -c1-32)"; }   # WINDOW AGE
job() {  # ID STATE LINE…
  printf 'script=/x/fcc-cloud\nname=%s\nmodel=sonnet\nstate=%s\nsince=%s\n' "${1:12:-5}" "$2" "$(date +%s)" > "$list/$1"
  printf '%s\n' "${@:3}" >> "$list/$1"
}
clear_all() { rm -f "$list"/0101* "$cloud"/.waits/*; rm -rf "$cloud"/0101*; }

# A job that window B sent back to work is on both HUDs, with a word on B's only.
J=0101-000000-shared-0001 note='you asked for the fix · job of another window'
for state in queued running checking done failed; do
  job $J $state session=a asked=b
  [[ $(hud a) == *shared* && $(hud a) != *"$note"* ]] || fail "$state, the owner: $(hud a)"
  [[ $(hud b) == *shared*"$note"* ]] || fail "$state, the window that asked: $(hud b)"
  [[ -z $(hud c) ]] || fail "$state, a third window: $(hud c)"
done
job $J running session=a asked=b
[[ $(FCC_LANG=hu hud b) == *'javítást kértél · más ablak munkája'* ]] || fail "Hungarian: $(FCC_LANG=hu hud b)"
job $J running session=a asked=a; [[ $(hud a) == *shared* && $(hud a) != *"$note"* ]] || fail "asked by the owner itself"
job $J running asked=b; [[ -z $(hud b) ]] || fail "a record without session= is nobody's: $(hud b)"
long=$(printf 'x%.0s' {1..300}); job $J running session=a asked=b "name=$long"$'\e[31m\a'
out=$(COLUMNS=60 hud b)
[[ $out == *'you asked for the fix'* && $out != *$'\e'* && $out != *$'\a'* ]] || fail "narrow: $out"
while IFS= read -r line; do (( ${#line} <= 60 )) || fail "too wide: $line"; done <<< "$out"
job $J running session=a asked=b; FCC_SESSION_ID=c "$bin/fcc-worker" adopt $J --force > /dev/null
grep -qx asked=b "$list/$J" && [[ -z $(hud a) && $(hud b) == *"$note"* ]] || fail "a third window took it"
FCC_SESSION_ID=b "$bin/fcc-worker" adopt $J --force > /dev/null
! grep -q '^asked=' "$list/$J" && grep -qx session=b "$list/$J" && [[ $(hud b) != *"$note"* ]] || fail "adopt left asked=: $(cat "$list/$J")"
clear_all; echo "ok: a job on two HUDs"

# Who started work of nobody: written by the launchers, shown in the view of all sessions.
source_of() { bash "$bin/fcc-cloud" _source; }
[[ $(FCC_SOURCE=haszno-main-health source_of) == haszno-main-health ]] || fail "FCC_SOURCE"
[[ $(FCC_SOURCE=$'  a\e[31m\n\tb ' source_of) == 'a [31m b' ]] || fail "control characters: $(FCC_SOURCE=$'  a\e[31m\n\tb ' source_of)"
wide=$(printf 'ő%.0s' {1..90}); [[ $(LC_ALL=C FCC_SOURCE=$wide source_of) == "${wide:0:60}" ]] || fail "60 characters"
[[ $(FCC_SOURCE=$'\n' source_of) == "$(source_of)" ]] || fail "an empty FCC_SOURCE"
eval "$(grep '^unit_of()' "$bin/fcc-cloud")"
unit() { printf '%s\n' "$1" | unit_of || true; }
[[ $(unit '0::/user.slice/user-1000.slice/user@1000.service/app.slice/haszno-main-health.service') == haszno-main-health ]] || fail "a user's timer"
[[ $(unit '0::/system.slice/night.service/sub') == night ]] || fail "a part below the unit"
[[ -z $(unit '0::/user.slice/user-1000.slice/user@1000.service/tmux.scope') ]] || fail "a terminal is no unit"

repo=$tmp/repo; mkdir -p "$repo/scripts"
printf '#!/bin/sh\n[ "$1" != swarm ] || echo 0101-000000-edit-00a1\n' > "$repo/scripts/server-worker.sh"
git -C "$repo" init -q; git -C "$repo" add -A; git -C "$repo" commit -qm first
printf 'server | edit | %s | read | look\n' "$repo" > "$tmp/rows"
FCC_SOURCE=night "$bin/fcc-worker" swarm -f "$tmp/rows" > "$tmp/out" 2>&1 || fail "swarm: $(cat "$tmp/out")"
grep -qx source=night "$list/0101-000000-edit-00a1" || fail "no source: $(cat "$list/0101-000000-edit-00a1")"
[[ $(top) == *edit*'timer: night · '* ]] || fail "source in the view of all sessions: $(top)"
[[ $(FCC_LANG=hu top) == *'időzítő: night · '* ]] || fail "Hungarian source"
FCC_SESSION_ID=me FCC_SOURCE=night "$bin/fcc-worker" swarm -f "$tmp/rows" > /dev/null 2>&1
! grep -q '^source=' "$list/0101-000000-edit-00a1" || fail "a source beside an owner"
clear_all
job $J running session= source=terminal; [[ $(top) == *'terminal · working'* && $(FCC_LANG=hu top) == *'terminál · dolgozik'* && -z $(hud a) ]] || fail "terminal: $(top)"
job $J done session= source=night; [[ $(top) == *'timer: night · done'* ]] || fail "a finished job: $(top)"
job $J running session=a source=night; [[ $(top) != *night* ]] || fail "the source of a job that has an owner by now"
job $J running session=; [[ $(top) == *'▸ working'* ]] || fail "a record without source: $(top)"
job $J running $'source=ni\e[31mght'; [[ $(top) == *'timer: ni'* && $(top) != *$'\e'* ]] || fail "control characters: $(top)"
clear_all
printf 'owner=\nstarted=%s\ncmd=make check\nsource=night\n' "$(date +%s)" > "$cloud/.waits/w"
[[ $(top) == *'timer: night · '*'waiting for a test machine · make check'* && -z $(hud a) ]] || fail "a waiting test: $(top)"
mkdir "$cloud/0101-000000-test-0001-a"
printf 'kind=test\ncaller=%s\nstarted=%s\ntime=900\nowner=\ncmd=make run\nsource=terminal\n' "$$" "$(date +%s)" > "$cloud/0101-000000-test-0001-a/job"
[[ $(top) == *'terminal · make run'* ]] || fail "a running test: $(top)"
clear_all; echo "ok: the source of work of nobody"

# The offer: open jobs of this repository whose window is closed, and nothing else.
git -C "$repo" worktree add -q "$tmp/tree"; git init -q "$tmp/else"; mkdir "$repo/sub"
beat closed 601; beat open 5
left() { job "$1" "${4:-running}" "session=$2" "dir=$3"; }   # ID WINDOW FOLDER [STATE]
A=0101-000000-left-0001 B=0101-000000-left-0002
left 0101-000000-open-0003 open "$repo"; left 0101-000000-nobody-0004 "" "$repo"; left 0101-000000-codex-0005 codex "$repo"
left 0101-000000-over-0006 closed "$repo" done; left 0101-000000-else-0007 closed "$tmp/else"; left 0101-000000-gone-0008 closed "$repo/gone"
left 0101-000000-ended-0009 closed "$repo"; mkdir "$cloud/0101-000000-ended-0009"; echo done > "$cloud/0101-000000-ended-0009/state"
[[ -z $(hud me "$repo") ]] || fail "an offer without a job to take: $(hud me "$repo")"
left $A closed "$tmp/tree"
[[ $(hud me "$repo") == '1 job whose window closed · fcc-worker adopt --here' ]] || fail "one job: $(hud me "$repo")"
left $B closed "$tmp/removed" queued; mkdir "$cloud/$B"; echo "store=$repo/.git" > "$cloud/$B/job"
for folder in "$repo" "$repo/sub" "$tmp/tree"; do
  [[ $(hud me "$folder") == '2 jobs whose window closed · fcc-worker adopt --here' ]] || fail "$folder: $(hud me "$folder")"
done
[[ $(FCC_LANG=hu hud me "$repo") == '2 munka gazdája bezárt · fcc-worker adopt --here' ]] || fail "Hungarian offer"
[[ $(env -u NO_COLOR "$bin/claude-fcc-hud" <<< "{\"session_id\":\"me\",\"cwd\":\"$repo\"}") == $'\e[2m2 jobs'* ]] || fail "not dim, or cwd is not used"
[[ $(COLUMNS=30 hud me "$repo") == *… && $(COLUMNS=60 hud me "$repo") == *--here ]] || fail "narrow offer"
for folder in "$tmp" "$tmp/none" ""; do [[ -z $(hud me "$folder") ]] || fail "an offer in '$folder': $(hud me "$folder")"; done
[[ $(FCC_HUD_ALL=1 hud '*' "$repo") != *adopt* ]] || fail "an offer in the view of all sessions"
frame=$(printf '{"session_id":"me","cwd":"%s"}' "$repo" | "$bin/claude-fcc-hud" --frame 1-1); [[ $frame != *adopt* && $frame == *'"ids": []'* ]] || fail "an offer in a frame: $frame"
left 0101-000000-mine-000a me "$repo"; [[ $(hud me "$repo") == *'2 jobs whose'*'1 running · 1 Claude'* ]] || fail "the offer counts as a worker: $(hud me "$repo")"
rm "$list/0101-000000-mine-000a"
# What it promises is what adopt --here takes.
(cd "$repo" && FCC_SESSION_ID=me "$bin/fcc-worker" adopt --here) > "$tmp/out"
[[ $(grep -c '^session=me$' "$list/$A" "$list/$B" | grep -c ':1$') == 2 && $(hud me "$repo") != *'whose window'* ]] || fail "adopt --here: $(cat "$tmp/out")"
echo "ok: the offer of a closed window's jobs"
