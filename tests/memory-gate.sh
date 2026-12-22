#!/usr/bin/env bash
# End to end: a Claude worker waits for memory, its -t time does not run, then it starts; with a
# short longest wait it ends as `no-memory` without ever starting. Fake model, fake meminfo.
set -euo pipefail
worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$tmp"
export FCC_CLAUDE_BIN="$tmp/model" FCC_DIAG_CACHE="$tmp/diag.json" FCC_MAX_LOAD_PER_CPU=0
export FCC_PROC_MEMINFO="$tmp/meminfo"
unset TMUX TMUX_PANE FCC_URL FCC_HOME FCC_MIN_FREE_MB FCC_LOAD_WAIT_MAX CODEX_THREAD_ID
cleanup() {
  "$worker" stop all >/dev/null 2>&1 || :
  rm -rf -- "$tmp"
}
trap cleanup EXIT
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/false "$tmp/systemd-run"
ln -s /bin/true "$tmp/tmux"
cat > "$tmp/model" <<'STUB'
#!/usr/bin/env bash
touch "$HOME/started"
read -r task
echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Read","input":{}}]}}'
echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]}}'
echo '{"type":"result","is_error":false,"result":"ok"}'
STUB
chmod +x "$tmp/model"
echo '{}' > "$FCC_DIAG_CACHE"
mem() { echo "MemAvailable: $(($1 * 1024)) kB" > "$tmp/meminfo"; }
until_true() { local i; for i in {1..100}; do "$@" && return; sleep .2; done; echo "FAIL: timed out on: $*"; "$worker" status; exit 1; }
run() { "$worker" run -m claude -t 2 -n "$1" -d "$tmp" "say ok"; }

mem 500
w=$FCC_WORKER_DIR/$(run waits)
until_true test -f "$w/queued"
sleep 4   # longer than -t
[[ ! -e $tmp/started && ! -e $w/exit ]] || { echo "FAIL: started on low memory"; exit 1; }
"$worker" status | grep -q 'queued (low memory: 500 MiB free, needs 3072)' || { echo "FAIL: status"; "$worker" status; exit 1; }
[[ ! -e $w/status-line ]] || { echo "FAIL: the line of a waiting worker was kept, so it could never show as lost"; exit 1; }
echo '{"session_id":"x"}' | FCC_HUD_ALL=1 FCC_LANG=en NO_COLOR=1 "${worker%/*}/claude-fcc-hud" |
  grep -q 'waiting for memory' || { echo "FAIL: HUD"; exit 1; }
mem 8000
until_true test -f "$w/exit"
[[ $(cat "$w/exit") == 0 && -e $tmp/started ]] || { echo "FAIL: did not run after the wait (exit $(cat "$w/exit"))"; exit 1; }
echo "ok: claude worker waits for memory"

rm "$tmp/started"; mem 500
w=$FCC_WORKER_DIR/$(FCC_LOAD_WAIT_MAX=1 run gives-up)
until_true test -f "$w/exit"
[[ $(cat "$w/exit") == 75 && ! -e $tmp/started ]] || { echo "FAIL: should not start (exit $(cat "$w/exit"))"; exit 1; }
"$worker" status | grep -q 'no-memory (low memory: 500 MiB free' || { echo "FAIL: status"; "$worker" status; exit 1; }
"$worker" result "${w##*/}" | grep -q 'not started: low memory' || { echo "FAIL: result"; exit 1; }

# A free worker takes no provider slot while memory is short.
(
  export ROOT=$tmp/free HELPERS=$tmp FCC_ROUTE_ID=local route_home=$tmp/route FCC_LOAD_WAIT_MAX=1
  mkdir -p "$ROOT/job"; echo model=a/one > "$ROOT/job/meta"
  source <(sed -n '/^meta_get() {/,/^# UI language:/p' "$worker")
  rc=0; claim_slot "$ROOT/job" || rc=$?
  [[ $rc == 75 && ! -e $ROOT/job/active && ! -e $ROOT/job/queued ]] || { echo "FAIL: free slot (rc $rc)"; exit 1; }
)

# A worker that only waits for a provider slot never writes the start stamp, and stamps when it
# really starts.
(
  export ROOT=$tmp/slots HELPERS=$tmp FCC_ROUTE_ID=local route_home=$tmp/route FCC_MAX_ACTIVE=1
  mkdir -p "$ROOT/job" "$ROOT/busy"; echo model=a/one > "$ROOT/job/meta"; echo model=b/two > "$ROOT/busy/meta"
  source <(sed -n '/^meta_get() {/,/^# UI language:/p;/^is_running() {/p' "$worker")
  echo $$ > "$ROOT/busy/pid"; touch "$ROOT/busy/active"; echo 1 > "$ROOT/.mem-start"; mem 8000
  polls=0
  sleep() { polls=$((polls + 1)); (( polls < 3 )) || touch "$ROOT/job/ctl.stop"; }
  MEM_WAITED=1 MEM_SINCE=$(($(date +%s) - 900))
  rc=0; claim_slot "$ROOT/job" || rc=$?
  [[ $rc == 130 && $(cat "$ROOT/.mem-start") == 1 ]] || { echo "FAIL: slot wait wrote the stamp (rc $rc)"; exit 1; }
  [[ $MEM_WAITED == 1 && -z $MEM_SINCE ]] || { echo "FAIL: slot wait state"; exit 1; }
  rm "$ROOT/busy/active" "$ROOT/job/ctl.stop"
  claim_slot "$ROOT/job"
  [[ $(cat "$ROOT/.mem-start") != 1 && -z $MEM_WAITED ]] || { echo "FAIL: real start did not stamp"; exit 1; }
)
echo "ok: only real starts are stamped"

# A later attempt that gets no memory keeps the earlier answer. The stub takes the memory away
# during the attempt before it.
rm "$tmp/model"
cat > "$tmp/model" <<'STUB'
#!/usr/bin/env python3
import json, os, re, struct, sys
critic = any("design reviewer" in a for a in sys.argv)
text = sys.stdin.read() if critic else json.loads(sys.stdin.readline())["message"]["content"]
case = re.search(r"CASE:(\w+)", text).group(1)
def say(**event): print(json.dumps(event), flush=True)
def use(name, ident, **params):
    say(type="assistant", message={"content": [{"type": "tool_use", "id": ident, "name": name, "input": params}]})
    say(type="user", message={"content": [{"type": "tool_result", "tool_use_id": ident, "is_error": False}]})
def no_memory():
    with open(os.environ["HOME"] + "/meminfo", "w") as f: f.write("MemAvailable: 1024 kB\n")
if critic:
    for name in ("mobile.png", "desktop.png"): use("Read", name, file_path=os.getcwd() + "/" + name)
    no_memory()
    say(type="result", is_error=False, result="- overlap\nVERDICT: FIX")
    sys.exit(0)
use("Read", "t")
shots = re.search(r'^  .* shots "URL" (.*)$', text, re.M)
if shots and case != "noshots":
    for name, width in (("mobile.png", 375), ("desktop.png", 1280)):
        with open(shots.group(1) + "/" + name, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", width, 800) + bytes(9))
if case != "repair": no_memory()
say(type="result", is_error=case == "retry", result="EARLIER-" + case)
STUB
chmod +x "$tmp/model"
ln -s /bin/true "$tmp/fcc-diag"
ln -s /bin/false "$tmp/fcc-serverstate"
printf '{"ts":%s,"healthy":["a/one","b/two"],"states":{"a/one":{"state":"ok"},"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
later() {  # CASE STATE EXIT RUN-ARGS…
  local c=$1 state=$2 code=$3; shift 3
  mem 8000; rm -f "$FCC_WORKER_DIR/.mem-start"
  w=$FCC_WORKER_DIR/$(FCC_LOAD_WAIT_MAX=1 "$worker" run -t 30 -n "$c" -d "$tmp" "$@" "CASE:$c")
  until_true test -f "$w/exit"
  "$worker" result "${w##*/}" > "$tmp/result"
  [[ $(cat "$w/exit") == "$code" ]] && "$worker" status | grep -F "${w##*/}" | grep -q " $state" &&
    grep -q "EARLIER-$c" "$tmp/result" || { echo "FAIL: $c (exit $(cat "$w/exit"))"; cat "$tmp/result" "$w/attempts.log"; exit 1; }
  echo "ok: $c"
}
FCC_FREE_RETRIES=0 later takeover no-memory 75 -k review
FCC_FREE_RETRIES=1 later retry no-memory 75
later noshots no-memory 75 -m claude -k design -a write
later repair "done" 0 -m claude -k design -a write
grep -q 'repair: not started' "$tmp/result" && ! grep -q '^reason=.' <(tac "$w/meta" | grep -m1 '^reason=') ||
  { echo "FAIL: repair report"; cat "$tmp/result" "$w/meta"; exit 1; }
later review "done" 0 -m claude -k design -a write
grep -q 'reviewer was not started' "$tmp/result" && ! grep -q '^reason=.' <(tac "$w/meta" | grep -m1 '^reason=') ||
  { echo "FAIL: skipped review report"; cat "$tmp/result" "$w/meta"; exit 1; }
echo "ok: memory-gate"
