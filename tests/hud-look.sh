#!/usr/bin/env bash
# What the HUD shows for a worker's shell commands, and who it says is working.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d); trap 'rm -rf "$root"' EXIT; tmp=$root
export FCC_WORKER_DIR=$tmp FCC_HOME=$tmp FCC_LANG=en NO_COLOR=1 FCC_HUD_FORCE_ALIVE=1 COLUMNS=110 LC_ALL=C.UTF-8  # widths are counted in characters
unset FCC_HUD_ALL FCC_HUD_STEPS FCC_HUD_ROWS

worker() {  # name, extra meta line, then one JSON Bash input per step
  local dir=$tmp/$1; mkdir "$dir"; printf 'session=s\nname=%s\nkind=task\n%s\n' "$1" "$2" > "$dir/meta"; shift 2
  for input; do printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":%s}]}}\n' "$input"; done > "$dir/out.json"
}
hud() { echo '{"session_id":"s"}' | bin/claude-fcc-hud; }
has() { [[ "$out" == *"$1"* ]] || { printf 'missing: %s\n%s\n' "$1" "$out"; exit 1; }; }
hasnt() { [[ "$out" != *"$1"* ]] || { printf 'unexpected: %s\n%s\n' "$1" "$out"; exit 1; }; }

worker one $'model=nvidia_nim/gpt-oss-120b' \
  '{"command":"cd /home/me/shop/.worktrees/a && export A=1; gx run-heavy -- pnpm test"}' \
  '{"command":"cat > /tmp/x/note.md <<'"'EOF'"'\nhello\nEOF"}' \
  '{"command":"cd /srv/a; ls","description":"List the shop files"}'
out=$(hud)
has 'FCC swarm · 1 running · 1 free'
has 'running pnpm test'
has 'writing note.md'
has '▸ List the shop files'
hasnt 'running List'
hasnt 'cd /home'

worker two $'phase=claude\naccount=claude4' '{"command":"for i in 1 2 3; do timeout 60 cat /home/me/shop/src/deep/file.ts; done"}'
worker three $'phase=claude\naccount=codex:work' '{"command":"cd /only/a/folder"}'
out=$(hud)
has '3 running · 1 free, 1 Claude, 1 Codex'
has 'cat …/file.ts'
has 'cd …/folder'
has '✻ Claude · claude4'  # no session start in the log yet
has '1/4 reading'
echo '{"type":"system","subtype":"init","cwd":"/a","model":"claude-sonnet-5-6"}' >> "$tmp/two/out.json"
out=$(hud)
has '✻ claude4'
has '3 running · 1 free, 1 Claude, 1 Codex · Sonnet 5.6'  # one model for all: named once, in the header
# Which part of the job: a change, then a check, then the end with its result.
step() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"%s","input":%s}]}}\n' "$1" "$2" >> "$tmp/two/out.json"; out=$(hud); }
step Bash '{"command":"pnpm test"}'; has '1/4 reading'
step Edit '{"file_path":"/a/b.ts","old_string":"x","new_string":"y"}'; has '2/4 writing'
step Read '{"file_path":"/a/c.ts"}'; has '2/4 writing'
step Bash '{"command":"pnpm test"}'; has '3/4 checking'
echo 0 > "$tmp/two/exit"; out=$(hud)
has '2 running · 1 free, 1 Codex · 1 done'
has '✓ two'
# What a finished worker answered stays readable for half a minute, a failure for ten.
echo '{"type":"result","result":"\n## Fixed **the menu**.\nMore."}' >> "$tmp/two/out.json"
touch -d '-15 seconds' "$tmp/two/exit"; out=$(hud)
has 'done · Fixed the menu.'
echo '{"type":"result","result":"Now I have it all. Let me compile.\n\n**VERDICT: CLEAN**"}' >> "$tmp/two/out.json"; out=$(hud)
has 'done · VERDICT: CLEAN'
touch -d '-40 seconds' "$tmp/two/exit"; out=$(FCC_HUD_FORCE_ALIVE='' hud)
hasnt 'two'
echo 1 > "$tmp/two/exit"; touch -d '-9 minutes' "$tmp/two/exit"; out=$(FCC_HUD_FORCE_ALIVE='' hud)
has 'failed (exit 1) 9m ago'
touch -d '-11 minutes' "$tmp/two/exit"; out=$(FCC_HUD_FORCE_ALIVE='' hud)
hasnt 'two'
rm "$tmp/two/exit"
# Narrow panes: every line fits, and nothing wraps.
for COLUMNS in 34 60; do export COLUMNS; while IFS= read -r line; do ((${#line} <= COLUMNS)) || { echo "too wide ($COLUMNS): $line"; exit 1; }; done < <(LC_ALL=C.UTF-8 hud); done
export COLUMNS=110
# A numbered name is replaced by what the folder is about; the task stands below, without the swarm rules before it.
FCC_WORKER_DIR=$tmp/named; tmp=$FCC_WORKER_DIR; mkdir "$tmp"
worker fix-1 'dir=/a/.worktrees/fix-swarm-feat-side-menu-90c51994-161930-82371-1' '{"command":"pnpm test"}'
printf '[swarm rules]\n- Do not commit.\n  Not even once.\n\n[design rules]\n- Look first.\n\n# Task B: Mend the menu\nmore\n' > "$tmp/fix-1/prompt.txt"
out=$(hud)
has '● feat-side-menu '
has 'task: Mend the menu'
hasnt 'Do not commit'
out=$(FCC_HUD_ROWS=20 hud)  # a pane of its own shows it too, when there is room
has 'task: Mend the menu'
out=$(FCC_HUD_ROWS=3 hud)
hasnt 'task:'
[ "$(wc -l <<< "$out")" -le 3 ] || { echo "higher than the pane: $out"; exit 1; }
# The same job started again: the older attempt goes, and alone it is not "0 running".
echo 1 > "$tmp/fix-1/exit"; cp -r "$tmp/fix-1" "$tmp/fix-1b"; echo 0 > "$tmp/fix-1b/exit"
out=$(hud)
has 'FCC swarm · 1 done'
hasnt '✗'
printf 'name=fix-1-r\n' >> "$tmp/fix-1b/meta"; out=$(hud)  # what `retry` calls it
hasnt '✗'
# The good retry leaves after half a minute, and does not bring the failure back.
touch -d '-5 minutes' "$tmp/fix-1/exit"; touch -d '-40 seconds' "$tmp/fix-1b/exit"; out=$(FCC_HUD_FORCE_ALIVE='' hud)
hasnt 'fix-1'; hasnt 'failed'
touch "$tmp/fix-1/exit" "$tmp/fix-1b/exit"
# Another task under the same name in the same folder is another job; a task may be a list.
printf '[swarm rules]\n- Do not commit.\n\n- Paint the door\n- Close it\n' > "$tmp/fix-1b/prompt.txt"; out=$(hud)
has '1 failed · 1 done'
rm "$tmp/fix-1b/exit"; out=$(hud)
has 'task: Paint the door'
echo 0 > "$tmp/fix-1b/exit"; cp "$tmp/fix-1/prompt.txt" "$tmp/fix-1b/"
# Many finished ones: three rows, all counted.
for i in 1 2 3 4 5; do worker "job-of-$i" ''; echo 0 > "$tmp/job-of-$i/exit"; done
out=$(hud)
has '6 done'
[ "$(grep -c '✓' <<< "$out")" = 3 ] || { echo "not three rows: $out"; exit 1; }
echo 1 > "$tmp/job-of-1/exit"; touch -d '-9 minutes' "$tmp/job-of-1/exit"; out=$(hud)
has '1 failed · 5 done'  # a failure keeps its row, however old
has '✗ job-of-1'
# The same first line, another task: another job.
for i in 1 2; do worker "rev$i" $'dir=/a/shop\nname=review'; printf 'Review the branch.\nFocus %s\n' "$i" > "$tmp/rev$i/prompt.txt"; echo 1 > "$tmp/rev$i/exit"; done
out=$(hud)
has '3 failed · 5 done'
# Jobs in the cloud: a good one leaves after half a minute, any other end after ten.
rm -rf "${tmp:?}"/*; mkdir "$tmp/.server"; export FCC_HUD_FORCE_ALIVE=''
job() { printf 'script=/x/fcc-cloud\nname=%s\nsession=s\nmodel=sonnet\nstate=%s\nsince=%s\n' "$1" "$1" "$(($(date +%s) - $2))" > "$tmp/.server/1229-120000-$1-00aa"; }
for state in done failed lost stopped; do
  job "$state" 20; out=$(hud); has "$state"; [[ $state != done || $out != *" 0s"* ]] || { echo "a finished job shows no working time as 0s: $out"; exit 1; }
  job "$state" 40; out=$(hud); if [[ $state == done ]]; then [[ -z $out ]] || { echo "a good job stays: $out"; exit 1; }; else has "$state"; fi
  job "$state" 610; out=$(hud); [[ -z $out ]] || { echo "$state stays: $out"; exit 1; }
  rm "$tmp/.server"/*
done
# A finished cloud job shows how long its last machine worked, not 0s.
job took 10; sed -i 's/^state=.*/state=done/' "$tmp/.server"/*took*; mkdir -p "$tmp/.cloud/1229-120000-took-00aa"
printf 'started=1\nstarted=%s\n' "$(($(sed -n 's/^since=//p' "$tmp/.server"/*took*) - 630))" > "$tmp/.cloud/1229-120000-took-00aa/job"
out=$(hud); has '10m 30s'; rm -rf "$tmp/.server"/* "$tmp/.cloud"
# Codex in its own cloud: its plan pays, only its remarks arrive, and it may wait for a place there first.
rm -rf "${tmp:?}"/*; export FCC_HUD_FORCE_ALIVE=1
said() { printf '{"type":"thread.started","thread_id":"a"}\n{"type":"item.completed","item":{"type":"agent_message","text":"%s"}}\n' "$2" > "$tmp/$1/log"; touch "$tmp/$1/began"; }
for name in gpt-a gpt-b gpt-c; do worker "$name" $'engine=gpt-cloud\nmodel=gpt-cloud'; touch -d '-20 minutes' "$tmp/$name/out.json"; done
said gpt-a 'Reading stats.ts first. Then the tests.'; touch "$tmp/gpt-b/began"
out=$(hud)
has '2 running · 2 Codex · 1 waiting'; has 'GPT · cloud'; has 'Reading stats.ts first.'; has 'started in the cloud'; has '○ gpt-c'; has 'waiting in line'
hasnt 'Then the tests'; hasnt 'stuck'; hasnt 'free'; hasnt 'silent'; hasnt '1/4'
touch -d '-5 minutes' "$tmp/gpt-a/log" "$tmp/gpt-a/began"; out=$(hud); hasnt 'stuck'
touch -d '-20 minutes' "$tmp/gpt-a/log" "$tmp/gpt-a/began"; out=$(hud); has '1 stuck'; has '▲ gpt-a'
rm -r "$tmp/gpt-b" "$tmp/gpt-c"; out=$(hud); has '⚠ 20m'  # alone it has lines of its own
said gpt-a 'befejezi a munkát.'; touch -d '-20 minutes' "$tmp/gpt-a/log" "$tmp/gpt-a/began"; out=$(hud); has '⚠ 20m'  # its words are no state of ours
said gpt-a 'Reading stats.ts first.'; touch -d '-5 minutes' "$tmp/gpt-a/log" "$tmp/gpt-a/began"; out=$(hud); has '▸ Reading stats.ts first.'; hasnt '⚠'
echo 'account=codex:work' >> "$tmp/gpt-a/meta"; echo 'planned_route=codex' >> "$tmp/gpt-a/meta"; echo 'phase=claude' >> "$tmp/gpt-a/meta"
out=$(hud); hasnt 'GPT · cloud'; has '1 Codex'  # a login here took it over
rm -rf "${tmp:?}"/*; export FCC_HUD_FORCE_ALIVE=''
# The view of one wave keeps all it started.
wave="7-$(($(date +%s) - 1000))"
for i in 0 1; do worker "end$i" "hud_wave=$wave"; echo "$i" > "$tmp/end$i/exit"; touch -d '-15 minutes' "$tmp/end$i/exit"; done
out=$(bin/claude-fcc-hud --frame "$wave" <<< '{"session_id":"s"}')
has 'end0'; has 'end1'; has '2/2'
echo 'HUD look checks passed'
