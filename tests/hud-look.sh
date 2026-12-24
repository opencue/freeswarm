#!/usr/bin/env bash
# What the HUD shows for a worker's shell commands, and who it says is working.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export FCC_WORKER_DIR=$tmp FCC_HOME=$tmp FCC_LANG=en NO_COLOR=1 FCC_HUD_FORCE_ALIVE=1 COLUMNS=110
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
rm "$tmp/two/exit"
# Narrow panes: every line fits, and nothing wraps.
for COLUMNS in 34 60; do export COLUMNS; while IFS= read -r line; do ((${#line} <= COLUMNS)) || { echo "too wide ($COLUMNS): $line"; exit 1; }; done < <(LC_ALL=C.UTF-8 hud); done
echo 'HUD look checks passed'
