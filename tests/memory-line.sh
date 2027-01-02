#!/usr/bin/env bash
# A detached worker outlasts a waiting caller and a refusal from the launcher.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR=$tmp
export FCC_CLAUDE_BIN="$tmp/model" FCC_DIAG_CACHE="$tmp/diag.json" FCC_MAX_LOAD_PER_CPU=0
export FCC_PROC_MEMINFO="$tmp/meminfo"
unset TMUX TMUX_PANE FCC_URL FCC_HOME FCC_MIN_FREE_MB FCC_LOAD_WAIT_MAX CODEX_THREAD_ID FCC_LAUNCHER
cleanup() {
  "$worker" stop all >/dev/null 2>&1 || :
  rm -rf -- "$tmp"
}
trap cleanup EXIT
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/false "$tmp/systemd-run"
ln -s /bin/true "$tmp/tmux"
echo '{}' > "$FCC_DIAG_CACHE"
cat > "$tmp/date" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == +%s ]]; then echo $(( $(/bin/date +%s) + $(<"$HOME/offset") ))
else exec /bin/date "$@"; fi
STUB
cat > "$tmp/model" <<'STUB'
#!/usr/bin/env bash
read -r task
if [[ ! -e $HOME/refused ]]; then
  echo 'MemAvailable: 1024 kB' > "$FCC_PROC_MEMINFO"
  touch "$HOME/refused"
  exit 75
fi
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Read","input":{}}]}}'
echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]}}'
echo '{"type":"result","is_error":false,"result":"ok"}'
STUB
chmod +x "$tmp/model" "$tmp/date"
soon() {
  local i
  for i in {1..120}; do "$@" && return; sleep .2; done
  echo "FAIL: $*"; "$worker" status; exit 1
}
run() { "$worker" run -m claude -n "$1" -d "$tmp" 'say ok'; }
echo 0 > "$tmp/offset"
echo 'MemAvailable: 1024 kB' > "$tmp/meminfo"
a=$FCC_WORKER_DIR/$(run background)
b=$FCC_WORKER_DIR/$(FCC_LAUNCHER=$$ run foreground)
soon test -f "$a/queued"
soon test -f "$b/queued"
echo 610 > "$tmp/offset"
soon test -f "$b/exit"
[[ $(<"$b/exit") == 75 && ! -e $a/exit && ! -e $tmp/refused ]]
echo 'MemAvailable: 8192000 kB' > "$tmp/meminfo"
soon test -f "$tmp/refused"
soon grep -q '^waiting_reason=low memory: Claude' "$a/meta"
soon test -f "$a/queued"
echo 650 > "$tmp/offset"
echo 'MemAvailable: 8192000 kB' > "$tmp/meminfo"
soon test -f "$a/exit"
[[ $(<"$a/exit") == 0 ]]

echo 'MemAvailable: 1024 kB' > "$tmp/meminfo"
c=$FCC_WORKER_DIR/$(run expires)
soon test -f "$c/queued"
echo 7900 > "$tmp/offset"
soon test -f "$c/exit"
[[ $(<"$c/exit") == 75 ]]
grep -q 'waited 7200 s' "$c/meta"

# The younger worker polls first on recovery. Even the adaptive gate must space starts.
export ROOT=$tmp/line FCC_HOME=$tmp
mkdir -p "$ROOT/old" "$ROOT/new"
touch "$tmp/adaptive-memory"
source <(sed -n '/^meta_get() {/,/^# UI language:/p;/^is_running() {/p' "$worker")
ram_guard() { return 0; }
for d in old new; do
  echo $$ > "$ROOT/$d/pid"
  echo 'waiting_reason=low memory: hold' > "$ROOT/$d/meta"
  date +%s > "$ROOT/$d/queued"
done
touch -d '1 minute ago' "$ROOT/old/queued"
rc=0; mem_step "$ROOT/new" || rc=$?
[[ $rc == 1 ]]
mem_step "$ROOT/old"
mem_start
rm "$ROOT/old/queued"
rc=0; mem_step "$ROOT/new" || rc=$?
[[ $rc == 1 ]]
# A stop interrupts even the longest pause on a machine without adaptive memory.
rm "$tmp/adaptive-memory"
ticks=0 mem_pause=15
sleep() { ticks=$((ticks + $1)); touch "$ROOT/new/ctl.stop"; }
queue_pause "$ROOT/new" mem_pause 0
[[ $ticks == 1 ]]
echo 'ok: background wait, launcher refusal, oldest first and stop'
