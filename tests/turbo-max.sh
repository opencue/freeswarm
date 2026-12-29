#!/usr/bin/env bash
# Offline first-progress watchdog, real detached workers and no provider clients.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" PATH="$tmp:$(getconf PATH)" FCC_BIN_DIR="$tmp" FCC_SESSION_ID=fixture
export FCC_WORKER_DIR="$tmp/.fcc/workers" FCC_DIAG_CACHE="$tmp/.fcc/diag.json"
export FCC_CLAUDE_BIN="$tmp/model" FCC_FAST_START=1 FCC_FLOW_MAX=1 FCC_FREE_RETRIES=0
export FCC_THINK_STALL=0 FCC_STALL=90 FCC_MAX_LOAD_PER_CPU=1 FCC_MIN_FREE_MB=512
export FCC_PROC_LOADAVG="$tmp/load" FCC_PROC_MEMINFO="$tmp/mem" FCC_NPROC=1 FCC_LOAD_WAIT_MAX=2
echo 'MemAvailable: 8192000 kB' >"$tmp/mem"
echo 20 >"$tmp/load"
unset TMUX TMUX_PANE FCC_HOME FCC_URL
mkdir -p "$HOME/.fcc" "$tmp/silent" "$tmp/progress"
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/false "$tmp/systemd-run"
ln -s /bin/true "$tmp/tmux"
ln -s /bin/false "$tmp/curl"
printf '{"ts":%s,"states":{"a/one":{"state":"ok"},"b/two":{"state":"ok"}}}\n' "$(date +%s)" >"$FCC_DIAG_CACHE"
cat >"$tmp/model" <<'STUB'
#!/usr/bin/env bash
read -r task
if [[ $PWD == */silent ]]; then
  echo '{"type":"user","message":{"content":[{"type":"text","text":"inspect"}]}}'
  echo '{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text","text":""}}}'
  sleep 60
  exit 1
fi
echo '{"type": "assistant", "message": {"content": [{"type": "text", "text": "reading"}]}}'
sleep 31
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"r","name":"Read","input":{}}]}}'
echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"r"}]}}'
echo '{"type":"result","is_error":false,"result":"ok"}'
STUB
chmod +x "$tmp/model"
launch() { bin/fcc-worker run -n "$1" -d "$tmp/$1" -a read -k planned -F on -t 45 "inspect"; }
silent=$FCC_WORKER_DIR/$(launch silent)
for i in {1..20}; do [[ -f $silent/queued ]] && break; sleep .1; done
[[ -f $silent/queued && ! -f $silent/child ]]
progress=$FCC_WORKER_DIR/$(launch progress)
for i in {1..55}; do
  [[ -s $silent/exit && -s $progress/exit ]] && break
  sleep 1
done
[[ $(cat "$silent/exit") == 125 && $(cat "$progress/exit") == 0 ]]
echo "ok: stalled free read stops, complete assistant text cancels fast-start timeout"
