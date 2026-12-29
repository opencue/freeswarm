#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C.UTF-8
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" FCC_WORKER_DIR="$tmp/workers" FCC_LANG=en NO_COLOR=1 COLUMNS=110
export FCC_HUD_INPUT_USD_PER_M=2 FCC_HUD_OUTPUT_USD_PER_M=4 CODEX_THREAD_ID=s
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID FCC_HOME FCC_HUD_ALL FCC_HUD_FORCE_ALIVE TMUX TMUX_PANE
[[ $(bin/codex-free-swarm planner status) == *"planner: disabled"* ]]
mkdir -p "$HOME/.config/freeswarm"
echo enabled > "$HOME/.config/freeswarm/planner"
[[ $(bin/codex-free-swarm planner status) == *"planner: enabled"* ]]
[[ $(bin/codex-free-swarm --lean planner status) == *"planner: disabled"* ]]
# Under planner mode, an explicit free row must fail offline without
# consulting accounts or silently trying a subscription.
(
  export PATH="$tmp/offline:$PATH" FCC_BIN_DIR="$tmp/offline"
  mkdir "$FCC_BIN_DIR"
  for cmd in systemctl curl; do ln -s /bin/false "$FCC_BIN_DIR/$cmd"; done
  ln -s /bin/true "$FCC_BIN_DIR/claude"
  export FCC_CLAUDE_BIN="$FCC_BIN_DIR/claude"
  echo 'import os; open(os.path.join(os.environ["HOME"], "unexpected-account"), "w").close()' > "$FCC_BIN_DIR/fcc-accounts"
  echo "free | pinned | $tmp | read | Find the heading" > "$tmp/pinned"
  if bin/codex-free-swarm "$tmp/pinned" > "$tmp/pin.log" 2>&1; then exit 1; fi
  grep -q 'fcc-server is not running' "$tmp/pin.log"
  [[ ! -e $tmp/unexpected-account ]]
)
rm "$HOME/.config/freeswarm/planner"
epoch=$(date +%s)
wave=777-$epoch
w=$FCC_WORKER_DIR/abc
mkdir -p "$w" "$FCC_WORKER_DIR/other"
printf 'session=s\nname=abc\nkind=lean\nmodel=gpt-oss\nstarted=%s\nhud_wave=%s\n' "$epoch" "$wave" > "$w/meta"
sed 's/session=s/session=different/' "$w/meta" > "$FCC_WORKER_DIR/other/meta"
echo 0 > "$w/exit"
printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":5}}' \
  '{"type":"result","result":"finished","usage":{"input_tokens":700,"cache_read_input_tokens":200,"cache_creation_input_tokens":100,"output_tokens":2000}}' > "$w/out.json"
frame() { bin/claude-fcc-hud --frame "$wave" <<< '{"session_id":"s"}'; }
FCC_HUD_FOCUS=abc frame | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["success"] and d["ids"] == ["abc"], d
assert all(s in d["lines"][0] for s in ("1/1", "100%", "3,000 tok", "$0.010 saved")), d
assert "gpt-oss" in d["lines"][1] and "gpt-oss" in d["card"]["head"], d'
frame | grep -q '1 ok'
cp "$w/exit" "$FCC_WORKER_DIR/other/"
cp "$w/out.json" "$FCC_WORKER_DIR/other/"
[[ $(bin/codex-free-swarm hud history) == *"1/1 ok"* ]]
[[ $(bin/codex-free-swarm hud stats) == *"Worker abc · 1/1 ok"* ]]
[[ $(bin/codex-free-swarm hud usage) == *'Last 7 days: 3,000 tok · 1/1 reported · ≈$0.010 saved'* ]]
paid=$FCC_WORKER_DIR/overflow
mkdir "$paid"
sed 's/kind=lean/kind=planned/; s/name=abc/name=overflow/' "$w/meta" > "$paid/meta"
echo $$ > "$paid/pid"
FCC_HUD_FOCUS=overflow frame | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "Routing" in d["card"]["head"] and "gpt-oss" not in d["card"]["head"], d'
cp "$w/exit" "$w/out.json" "$paid/"
printf 'phase=claude\nplanned_route=codex\n' >> "$paid/meta"
[[ $(bin/claude-fcc-hud <<< '{"session_id":"s"}') == *"Codex · overflow"* ]]
FCC_HUD_FOCUS=overflow frame | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "Codex" in d["card"]["head"] and "subscription" in str(d["card"]["fields"]), d'
usage=$(bin/codex-free-swarm hud usage)
[[ $usage == *"6,000 tok · 2/2 reported · ≈\$0.010 saved"* && $usage == *"Codex: 3,000"* ]]
[[ $usage == *"FCC overflow: 1/2 jobs · 3,000 tok"* ]]
[[ $(bin/codex-free-swarm hud history) == *"overflow · Codex · FCC overflow"* ]]
[[ $(bin/codex-free-swarm hud stats) == *"Model Codex"* ]]
sed -i 's/planned_route=codex/planned_route=claude/' "$paid/meta"
[[ $(bin/codex-free-swarm hud usage) == *"Claude: 3,000"* ]]
[[ $(bin/claude-fcc-hud <<< '{"session_id":"s"}') == *"Claude · "* ]]
echo 'planned_account=claude4' >> "$paid/meta"
echo '{"type":"system","subtype":"init","model":"claude-sonnet-5-6"}' >> "$paid/out.json"
FCC_HUD_FOCUS=overflow frame | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "Claude Sonnet 5.6" in d["card"]["head"] and "gpt-oss" not in d["card"]["head"], d
assert "FCC unavailable · Claude subscription · claude4" in str(d["card"]["fields"]), d'
mv "$w/exit" "$w/exit.bak"
usage=$(bin/codex-free-swarm hud usage)
[[ $usage == *"Claude: 3,000"* && $usage != *"saved"* ]]
[[ $usage == *"FCC overflow: 1/1 jobs · 3,000 tok"* ]]
mv "$w/exit.bak" "$w/exit"
mv "$paid/out.json" "$paid/out.bak"
[[ $(bin/codex-free-swarm hud usage) == *"FCC overflow: 1/2 jobs · —"* ]]
echo '{"type":"assistant","message":{"usage":{"input_tokens":10,"output_tokens":5}}}' > "$paid/out.json"
[[ $(bin/codex-free-swarm hud usage) == *"FCC overflow: 1/2 jobs · 15+ tok"* ]]
mv "$paid/out.bak" "$paid/out.json"
sed -i '/^planned_route=/d; /^planned_account=/d' "$paid/meta"
echo 'account=codex:work' >> "$paid/meta"
[[ $(bin/codex-free-swarm hud usage) != *"FCC overflow:"* ]]
FCC_HUD_FOCUS=overflow frame | python3 -c '
import json, sys
assert "Codex subscription · work" in str(json.load(sys.stdin)["card"]["fields"])'
echo 75 > "$paid/exit"
rm "$paid/out.json"
echo 'planned_route=codex' >> "$paid/meta"
for reason in no-codex-capacity no-subscription-capacity; do
  echo "reason=$reason" >> "$paid/meta"
  [[ $(bin/codex-free-swarm hud stats) == *"Model Unavailable"* ]]
  [[ $(bin/claude-fcc-hud <<< '{"session_id":"s"}') == *"Unavailable"* ]]
  [[ $(bin/codex-free-swarm hud usage) == *"Unavailable: —"* ]]
  [[ $(bin/codex-free-swarm hud usage) != *"FCC overflow:"* ]]
done
echo 'capacity_reason=reserve' >> "$paid/meta"
FCC_HUD_FOCUS=overflow frame | grep -q 'Quota reserved for priority work'
rm -r "$paid"
mkdir "$FCC_WORKER_DIR/running"
cp "$w/meta" "$FCC_WORKER_DIR/running/"
echo $$ > "$FCC_WORKER_DIR/running/pid"
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"r","name":"Read","input":{"file_path":"src/active.py"}}]}}' > "$FCC_WORKER_DIR/running/out.json"
FCC_HUD_FOCUS=running frame | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert "active.py" in str(d["card"]["fields"]) and "▸" in d["lines"][1], d'
echo "$epoch" > "$FCC_WORKER_DIR/running/queued"
touch "$FCC_WORKER_DIR/running/ctl.priority"
FCC_HUD_FOCUS=running frame | python3 -c '
import json, sys
card = json.load(sys.stdin)["card"]
assert card["queued"] and card["priority"], card'
rm "$FCC_WORKER_DIR/running/"{queued,ctl.priority}
FCC_HUD_TYPICAL=60 frame | grep -q 'ETA ~'
if FCC_SESSION_ID=different FCC_HUD_WAVE="$wave" bin/fcc-worker _hud_control stop running; then exit 1; fi
[[ ! -e $FCC_WORKER_DIR/running/ctl.stop ]]
rm -r "$FCC_WORKER_DIR/running"
mkdir "$FCC_WORKER_DIR/lost"
sed "s/$wave/778-$epoch/" "$w/meta" > "$FCC_WORKER_DIR/lost/meta"
echo 2147483647 > "$FCC_WORKER_DIR/lost/pid"
bin/claude-fcc-hud --frame "$wave+778-$epoch" <<< '{"session_id":"s"}' | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["failed"] and not d["success"] and sorted(d["ids"]) == ["abc", "lost"], d'
echo 1 > "$w/exit"
frame | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert not d["success"] and d["failed"] and "failed" in d["lines"][0], d'

command -v tmux >/dev/null || exit 0
unset FCC_URL FCC_DIAG_CACHE FCC_BIN_DIR FREESWARM_BIN
export PATH="$tmp:$PATH" FCC_CLAUDE_BIN="$tmp/fake" FCC_FREE_RETRIES=0
export FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/false "$tmp/systemd-run"
mkdir -p "$HOME/.fcc" "$tmp/task"
printf '{"ts":%s,"states":{"a/one":{"state":"ok"}}}\n' "$epoch" > "$HOME/.fcc/diag.json"
cat > "$tmp/fake" <<'FAKE'
#!/usr/bin/env bash
read -r task
if [[ ! -e started ]]; then touch started; exec sleep 45; fi
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"read","name":"Read"}]}}'
echo '{"type":"result","is_error":false,"result":"ok"}'
FAKE
chmod +x "$tmp/fake"
socket=$tmp/tmux.sock
trap 'tmux -S "$socket" kill-server 2>/dev/null || :; rm -rf -- "$tmp"' EXIT
TMUX_PANE=$(tmux -S "$socket" -f /dev/null new-session -dP -x 110 -y 35 -F '#{pane_id}' 'sleep 100')
export TMUX_PANE TMUX="$socket,1,0"
# Simulate a tmux server started before this shell selected its worker binary.
tmux set-environment -g FCC_CLAUDE_BIN /bin/false
pane=$(FCC_HUD_WAVE="$wave" FCC_HUD_CLOSE_SECONDS=1 bin/codex-free-swarm hud)
wait_for() {
  for _ in {1..70}; do
    [[ $(tmux capture-pane -pt "$pane") == *"$1"* ]] && return 0
    sleep .1
  done
  echo "Timed out waiting for: $1" >&2
  tmux capture-pane -pt "$pane" >&2
  return 1
}
tmux set-option -p -t "$pane" @fcc_outcome "$wave:1"
wait_for 'failed'
wait_for 'q close'
sleep 2
[[ $(tmux display-message -pt "$pane" '#{pane_height}') == 2 ]]
tmux send-keys -t "$pane" c
sleep 2
[[ $(tmux display-message -pt "$pane" '#{pane_height}') == 1 ]]
tmux send-keys -t "$pane" c
wait_for 'gpt-oss'
tmux send-keys -t "$pane" h
wait_for '0/1 ok'
tmux send-keys -t "$pane" q
wait_for 'failed'
echo 'retry_blocked=1' >> "$w/meta"
cat >> "$w/out.json" <<'JSON'
[ERROR] provider unavailable
{"type":"item.completed","item":{"type":"error","message":"stream closed"}}
{"type":"turn.failed","error":{"message":"quota exceeded"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"Árvíztűrő tükörfúrógép → this full sentence fits across the worker panel without wrapping."}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","id":"a","input":{"file_path":"a.py","old_string":"old","new_string":"updated"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"untracked-read"},{"type":"tool_result","tool_use_id":"a","is_error":false}]}}
JSON
tmux send-keys -t "$pane" -l $'\033[<0;4;2M'
wait_for 'Overview'
wait_for 'possible edits'
wait_for '1 file'
wait_for 'finished'
tmux send-keys -t "$pane" -l $'\033[<0;17;2M'
wait_for 'Árvíztűrő tükörfúrógép → this full sentence fits across the worker panel without wrapping.'
wait_for 'result: finished'
wait_for 'provider unavailable'
wait_for 'quota exceeded'
wait_for 'stream closed'
[[ $(tmux capture-pane -pt "$pane") != *'tool_result'* ]]
tmux send-keys -t "$pane" d
wait_for '+updated'
wait_for '+1 −1'
[[ $(tmux capture-pane -ept "$pane") != *$'\033['* ]]
tmux send-keys -t "$pane" o
wait_for 'Result'
tmux send-keys -t "$pane" r
wait_for 'Confirm retry'
tmux send-keys -t "$pane" q
echo 0 > "$w/exit"
tmux set-option -p -t "$pane" @fcc_outcome "$wave:0"
for _ in {1..70}; do
  [[ $(tmux list-panes | wc -l) == 1 ]] && break
  sleep .1
done
[[ $(tmux list-panes | wc -l) == 1 ]]

# A launcher may disappear before it writes @fcc_outcome. Do not close
# between workers while it is alive, but retire its completed orphan HUD.
sleep 20 &
launcher=$!
orphan=$launcher-$epoch
sed -i "s/^hud_wave=.*/hud_wave=$orphan/" "$w/meta"
pane=$(FCC_HUD_WAVE="$orphan" FCC_HUD_CLOSE_SECONDS=1 FCC_HUD_FAILURE_SECONDS=1 bin/codex-free-swarm hud)
wait_for '100%'
sleep 2
[[ $(bin/codex-free-swarm hud status) == "$pane" ]]
tmux set-option -p -t "$pane" @fcc_wave "$orphan+$$-$epoch"
kill "$launcher"
wait "$launcher" || :
for other in "$$-$epoch" unknown; do
  tmux set-option -p -t "$pane" @fcc_wave "$orphan+$other"
  sleep 3
  [[ $(bin/codex-free-swarm hud status) == "$pane" ]]
done
late="$FCC_WORKER_DIR/late"
mkdir "$late"
echo $$ > "$late/pid"
sed 's/^name=abc/name=late/' "$w/meta" > "$late/meta"
tmux set-option -p -t "$pane" @fcc_wave "$orphan"
wait_for '1/2'
sleep 3
[[ $(bin/codex-free-swarm hud status) == "$pane" ]]
echo 0 > "$late/exit"
for _ in {1..70}; do
  [[ $(tmux list-panes | wc -l) == 1 ]] && break
  sleep .1
done
[[ $(tmux list-panes | wc -l) == 1 ]] || { echo 'finished orphan HUD stayed open' >&2; exit 1; }
sed -i "s/^hud_wave=.*/hud_wave=$wave/" "$w/meta"

# A failed batch times out too, but not while reading its details.
echo 1 > "$w/exit"
sed -i '/^retry_blocked=/d' "$w/meta"
echo 'allow=Read,Edit,Write' >> "$w/meta"
tmux set-environment -gu NO_COLOR
pane=$(FCC_HUD_WAVE="$wave" FCC_HUD_FAILURE_SECONDS=3 bin/codex-free-swarm hud)
tmux set-option -p -t "$pane" @fcc_outcome "$wave:1"
wait_for 'q close'
tmux send-keys -t "$pane" 1
wait_for 'Overview'
sleep 4
wait_for 'Overview'
row=$(tmux capture-pane -pt "$pane" | awk '/r retry/{print NR;exit}')
tmux send-keys -t "$pane" -l $'\033[<0;13;'"$row"'M'
wait_for 'Confirm retry'
tmux send-keys -t "$pane" n
wait_for 'r retry'
tmux send-keys -t "$pane" d
wait_for '+updated'  # The overview already shows the same counts.
wait_for '+1 −1'
colored=$(tmux capture-pane -ept "$pane")
[[ $colored == *$'\033[31m-old'* && $colored == *$'\033[32m+updated'* ]]
[[ $colored != *$'\033[31m--- a/'* && $colored != *$'\033[32m+++ b/'* ]]
tmux set-environment -g NO_COLOR 1
tmux send-keys -t "$pane" q
wait_for 'q close'
for _ in {1..70}; do
  [[ $(tmux list-panes | wc -l) == 1 ]] && break
  sleep .1
done
[[ $(tmux list-panes | wc -l) == 1 ]]
echo 0 > "$w/exit"

# The real control handler must target one verified worker, then create a
# separate free retry without recursively opening a monitor.
control=888-$epoch
id=$(FCC_HUD_READY=1 FCC_HUD_WAVE="$control" bin/fcc-worker run -F off -k lean -n control -d "$tmp/task" -a read inspect)
grep -qx 'session=s' "$FCC_WORKER_DIR/$id/meta"
pane=$(FCC_HUD_WAVE="$control" bin/codex-free-swarm hud)
wait_for 'control'
wait_for 'Codex 0'
wait_for 'Claude 0'
for _ in {1..100}; do [[ -f $tmp/task/started ]] && break; sleep .1; done
[[ -f $tmp/task/started ]]
tmux send-keys -t "$pane" 1
wait_for 's stop'
tmux send-keys -t "$pane" s
wait_for 'Confirm stop'
tmux send-keys -t "$pane" y
wait_for 'r retry'
[[ -f $FCC_WORKER_DIR/$id/ctl.stop ]]
wait_for 'm next FCC'
tmux send-keys -t "$pane" m
wait_for 'Confirm retry-next'
tmux send-keys -t "$pane" n
wait_for 'r retry'
for _ in {1..120}; do [[ -s $FCC_WORKER_DIR/$id/exit ]] && break; sleep .1; done
grep -qx 130 "$FCC_WORKER_DIR/$id/exit"
row=$(tmux capture-pane -pt "$pane" | awk '/r retry/{print NR;exit}')
tmux send-keys -t "$pane" -l $'\033[<0;13;'"$row"'M'
wait_for 'control-r-'
for _ in {1..120}; do compgen -G "$FCC_WORKER_DIR/*-control-r-*/exit" >/dev/null && break; sleep .1; done
grep -qx 0 "$FCC_WORKER_DIR"/*-control-r-*/exit
[[ $(tmux list-panes | wc -l) == 2 ]]
bin/codex-free-swarm hud close

# Exercise the real launcher without starting any provider.
cp bin/codex-free-swarm "$tmp/"
cat > "$tmp/fcc-worker" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == hud ]]; then exec sleep 30; fi
read -r input || exit 99
if [[ $input == hold ]]; then
  trap 'exit 143' TERM
  echo "$FCC_HUD_WAVE" > "$HOME/ready"
  while :; do sleep .1; done
fi
exit "$input"
STUB
chmod +x "$tmp/fcc-worker"
touch "$tmp/tasks"
"$tmp/codex-free-swarm" "$tmp/tasks" <<< hold &
launcher=$!
for _ in {1..50}; do [[ -s $tmp/ready ]] && break; sleep .1; done
active=$(cat "$tmp/ready")
pane=$("$tmp/codex-free-swarm" hud status)
rc=0
"$tmp/codex-free-swarm" "$tmp/tasks" <<< 7 || rc=$?
[[ $rc == 7 && $(tmux display-message -pt "$pane" '#{@fcc_wave}') == "$active+"* ]]
kill -TERM "$launcher"
wait "$launcher" || rc=$?
[[ $rc == 143 && $(tmux display-message -pt "$pane" '#{@fcc_outcome}') == *":7,$active:143" ]]
