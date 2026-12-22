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
# Narrow panes: every line fits, and nothing wraps.
for COLUMNS in 34 60; do export COLUMNS; while IFS= read -r line; do ((${#line} <= COLUMNS)) || { echo "too wide ($COLUMNS): $line"; exit 1; }; done < <(LC_ALL=C.UTF-8 hud); done
echo 'HUD look checks passed'

# Background: this session's checks (found by their process) and its workers on another machine (one file each).
mkdir -p "$tmp/remote" "$tmp/shop"
job() { printf 'session=%s\nname=%s\nmodel=opus\nstate=%s\nseconds=65\n' "$2" "$1" "$3" > "$tmp/remote/$1"; }
job audit s running; job later s queued; job foreign other running; job old s running; touch -d '10 minutes ago' "$tmp/remote/old"
printf 'sleep 30\n' > "$tmp/remote-check.sh"
check() { (cd "$tmp/shop" && CLAUDE_CODE_SESSION_ID=$1 exec bash "$tmp/remote-check.sh" x > "$2" 2>&1) & pids+=($!); }
pids=(); trap 'kill "${pids[@]}" 2>/dev/null || :; rm -rf "$tmp"' EXIT
printf '[remote-check] abc: x\n[remote-check] waiting for a free place\n' > "$tmp/wait.log"; printf 'Tests 12 passed\n' > "$tmp/run.log"
check s /dev/null; check other /dev/null; sleep 0.5
out=$(hud)
has 'Background · 2 on the server · 1 check'
has 'audit'; has '▸ running  1m 5s'; has '⏳ queued'
hasnt 'foreign'; hasnt ' old '
has '◌ shop '
kill "${pids[@]}"; wait "${pids[@]}" 2>/dev/null || :
pids=(); (cd "$tmp/shop" && CLAUDE_CODE_SESSION_ID=s exec bash "$tmp/remote-check.sh" x >> "$tmp/wait.log" 2>&1) & pids+=($!)
sleep 0.5; out=$(hud); has '⏳ queued'
kill "${pids[@]}"; wait "${pids[@]}" 2>/dev/null || :
pids=(); (cd "$tmp/shop" && CLAUDE_CODE_SESSION_ID=s exec bash "$tmp/remote-check.sh" x >> "$tmp/run.log" 2>&1) & pids+=($!)
sleep 0.5; out=$(hud); has 'Tests 12 passed'
out=$(FCC_HUD_ROWS=20 hud); hasnt 'Background'
echo 'background: ok'
