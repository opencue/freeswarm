#!/usr/bin/env bash
# Real scheduler, fake model. No credentials, real service or network calls.
set -euo pipefail
export LC_ALL=C.UTF-8  # Count the summary's ellipsis as one character, not three bytes.
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp:$(getconf PATH):$PATH"
export HOME=$tmp FCC_WORKER_DIR="$tmp/.fcc/workers" FCC_SESSION_ID=test
export FCC_MAX_LOAD_PER_CPU=0 FCC_MIN_FREE_MB=0 FCC_DIAG_CACHE="$HOME/.fcc/diag.json" FCC_MAX_ACTIVE=6 FCC_FREE_RETRIES=1
export FCC_CLAUDE_BIN="$tmp/fake" FCC_REQUIRE_WRITES=1 FCC_LEAN_MAX_TURNS=8
export FCC_BIN_DIR="$tmp" FCC_TEST_SECRET=private-sentinel
export NVIDIA_API_KEY=sentinel GH_TOKEN=sentinel OPENAI_API_KEY=sentinel ANTHROPIC_CUSTOM_HEADERS=sentinel
unset TMUX TMUX_PANE FCC_URL FCC_HOME
mkdir -p "$HOME/.fcc" "$tmp"/{read,write,repair,recheck,failed,denied,fixed,partial,recovered,pending,malformed}
echo 'open("unexpected-import", "w").close()' > "$tmp/write/json.py"
ln -s /bin/true "$tmp/systemctl"
ln -s /bin/false "$tmp/systemd-run"
ln -s /bin/true "$tmp/tmux"
# Keep automatic probes after a stall away from the fixture's model pool.
exec {diag_lock}>"$HOME/.fcc/diag.lock"
flock "$diag_lock"
printf '{"ts":%s,"states":{"a/one":{"state":"ok"},"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
cat > "$tmp/missing.jsonl" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tool_1","name":"Edit","input":{"file_path":"/fixture/lean-swarm.sh","old_string":"","new_string":""}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool_1","is_error":true,"content":"<tool_use_error>File does not exist.</tool_use_error>"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tool_2","name":"Edit","input":{"file_path":"/fixture/lean-swarm.sh","old_string":"","new_string":""}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool_2","is_error":true,"content":"<tool_use_error>File does not exist.</tool_use_error>"}]}}
JSON

# Claude can omit is_error on success, but an empty tool_result is not
# a successful write without a matching structured edit receipt.
(
  source <(sed -n '/^edit_status() {/,/^}/p' bin/fcc-worker)
  sed -n '1s/"Edit"/"Write"/p' "$tmp/missing.jsonl" > "$tmp/receipt.jsonl"
  echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool_1"}]}}' >> "$tmp/receipt.jsonl"
  [[ $(edit_status "$tmp/receipt.jsonl") == '0 failed' ]]
  sed -i '2s/{/{"tool_use_result":{"type":"create","filePath":"\/fixture\/lean-swarm.sh","structuredPatch":[]},/' "$tmp/receipt.jsonl"
  [[ $(edit_status "$tmp/receipt.jsonl") == '0 wrote' ]]
  # Complete lines only: a split result must trigger once, not again on every delta.
  head -1 "$tmp/missing.jsonl" > "$tmp/live.jsonl"
  pos=$(stat -c %s "$tmp/live.jsonl")
  sed -n '2p' "$tmp/missing.jsonl" | head -c -1 >> "$tmp/live.jsonl"
  [[ $(edit_status "$tmp/live.jsonl" 0) == "0 unchanged $pos" ]]
  printf '\n' >> "$tmp/live.jsonl"
  size=$(stat -c %s "$tmp/live.jsonl")
  [[ $(edit_status "$tmp/live.jsonl" "$pos") == "1 failed $size" ]]
  echo '{"type":"stream_event"}' >> "$tmp/live.jsonl"
  [[ $(edit_status "$tmp/live.jsonl" "$size") == "0 unchanged $(stat -c %s "$tmp/live.jsonl")" ]]
)

cat > "$FCC_CLAUDE_BIN" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
IFS= read -r task
[[ -z ${FCC_TEST_SECRET:-}${NVIDIA_API_KEY:-}${GH_TOKEN:-}${OPENAI_API_KEY:-}${ANTHROPIC_CUSTOM_HEADERS:-} ]]
[[ $ANTHROPIC_API_KEY == fcc-local && $* != *--bare* ]]
if [[ ${PWD##*/} == maxturns ]]; then [[ $* == *"--max-turns 24"* ]]; else [[ $* == *"--max-turns 8"* ]]; fi
[[ $* == *"--system-prompt "* && $* == *"--permission-mode dontAsk"* ]]
# A good result, or one at the turn limit, with the tools that were refused.
result() {  # SUBTYPE IS_ERROR TOOL...
  python3 -I -c 'import json,sys; print(json.dumps({"type":"result","subtype":sys.argv[1],"is_error":sys.argv[2]=="1","result":"answer",
    "permission_denials":[{"tool_name":t} for t in sys.argv[3:]]}, separators=(",", ":")))' "$@"
}
used='{"type":"assistant","message":{"content":[{"type":"tool_use","id":"read","name":"Read"}]}}'
worked='{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"read","content":"text"}]}}'
case ${PWD##*/} in
  outside) [[ $* == *"The file tools see only this folder."* ]]; echo "$used"; echo "$worked"; result success 0 Read Glob Grep; exit ;;
  all-refused) echo "$used"; echo "${worked/\"content\":\"text\"/\"content\":\"refused\",\"is_error\":true}"; result success 0 Read; exit ;;
  no-answer) echo "$used"; echo "$worked"; result success 0 Read | sed -E 's/"result":"[^"]*"/"result":""/'; exit ;;
  no-edit) echo "$used"; result success 0 Read Edit; exit ;;
  no-write) echo "$used"; result success 0 Write; exit ;;
  no-bash) echo "$used"; result success 0 Grep Bash; exit ;;
  no-other) echo "$used"; result success 0 WebFetch; exit ;;
  maxturns) echo "$used"; result error_max_turns 1 Read; exit 1 ;;
  silent|asked|quoted) result success 0; exit ;;
  stallchanged)
    head -1 "$HOME/missing.jsonl"
    sleep 30 ;;
  stallclean)
    sleep 30 ;;
  read)
    [[ $* == *"--tools Read Glob Grep"* && $* != *Bash* ]]
    echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"read","name":"Read"}]}}' ;;
  denied)
    sed 's/File does not exist\./Permission denied/' "$HOME/missing.jsonl" ;;
  mixed-denial)
    head -2 "$HOME/missing.jsonl"
    echo '{"type":"result","is_error":true,"permission_denials":[{"tool_name":"Write"}]}'
    exit 1 ;;
  partial|recovered|pending|malformed)
    if [[ $PWD == */pending ]]; then
      head -1 "$HOME/missing.jsonl"
    elif [[ $PWD == */malformed ]]; then
      head -2 "$HOME/missing.jsonl" | sed 's/"file_path"/"not_file_path"/'
    else
      head -2 "$HOME/missing.jsonl" | sed 's/File does not exist\./String not found/'
    fi
    sed -n '3s/lean-swarm.sh/another.sh/p' "$HOME/missing.jsonl"
    echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool_2","is_error":false}]}}'
    if [[ $PWD == */recovered ]]; then
      sed -n '3s/tool_2/tool_3/p' "$HOME/missing.jsonl"
      echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool_3","is_error":false}]}}'
    fi ;;
  fixed)
    head -2 "$HOME/missing.jsonl"
    sed -n '3s/"Edit"/"Write"/p' "$HOME/missing.jsonl"
    echo ok > marker
    echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool_2","is_error":false,"content":"done"}]}}' ;;
  *)
    [[ $* == *'--tools Read Glob Grep Edit Write'* ]]
    if [[ $PWD == */repair && $task != *HANDOFF* ]]; then
      cat "$HOME/missing.jsonl"
      # A weak model can still claim success after two failed Edits.
    else
      if [[ $PWD == */repair ]]; then [[ $task == *Write* ]]; fi
      if [[ $PWD != */recheck || $task == *HANDOFF* ]]; then echo ok > marker; fi
      echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"write","name":"Write","input":{"file_path":"marker"}}]}}'
      echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"write","is_error":false,"content":"done"}]}}'
    fi ;;
esac
python3 -I -c 'import json; print(json.dumps({"type":"result","is_error":False,"result":"ok\n\033[31m" + "long reply "*400}))'
FAKE
chmod +x "$FCC_CLAUDE_BIN"

# Codex workers must retain FCC's own isolated home, not re-enter Cue through
# the user's shim after a local guard wrapper resolves the next codex on PATH.
mkdir -p "$tmp/cue/shims"
export PATH="$tmp/cue/shims:$PATH" FCC_CODEX_HOME="$tmp/codex-home"
cat > "$tmp/fcc-codex" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
[[ $CODEX_HOME == "$FCC_CODEX_HOME" && $PATH != *"/cue/shims:"* ]]
[[ -z ${FCC_TEST_SECRET:-}${NVIDIA_API_KEY:-}${GH_TOKEN:-}${OPENAI_API_KEY:-}${ANTHROPIC_CUSTOM_HEADERS:-} ]]
[[ $* == *"-s read-only"* ]]
[[ ${!#} == - ]]
cat > "$HOME/received"
grep -q 'end-of-brief' "$HOME/received"
if [[ $* == *"--ephemeral"* ]]; then
  [[ $* == *"skills.include_instructions=false"* ]]
else
  touch "$HOME/regular-read"
fi
echo '{"type":"item.completed","item":{"type":"command_execution","command":"ls"}}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"read ok"}}'
echo '{"type":"turn.completed"}'
FAKE
chmod +x "$tmp/fcc-codex"
ln -s /bin/true "$tmp/codex"
# Larger than Linux's common per-argument limit. Both the scheduler and
# the Codex launcher must keep the actual task off their command lines.
printf '%0140000d\nend-of-brief\n' 0 > "$tmp/brief"
echo "codex | cx | $tmp/read | read | @$tmp/brief" > "$HOME/tasks"
bin/fcc-worker swarm --lean -f "$HOME/tasks" > "$tmp/summary"
tail -2 "$HOME/received" | cmp - "$tmp/brief"
grep -q ' done check=- | read ok' "$tmp/summary"
[[ ! -e $HOME/regular-read ]]

# Planner dispatch: no real account, no network. A busy free slot is not a
# failed attempt and must never enqueue or start the free client first.
(
  export FCC_CODEX_BIN="$tmp/paid-codex"
  export FCC_WORKER_DIR="$tmp/planner-workers"
  cat > "$tmp/fcc-accounts" <<'PY'
import os, sys
if sys.argv[1:] == ["overflow"]:
    cmd, account = "pick", os.getenv("FAKE_OVERFLOW", "codex:auto")
else:
    cmd, account = sys.argv[1:]
if cmd == "pick":
    assert account in ("codex:auto", "claude-auto")
    selected = "claude2" if account == "claude-auto" else "codex:fake"
    print(f"full {account} 1" if os.getenv("NO_PLAN") else f"ok {selected} 1")
elif cmd == "home":
    assert account in ("codex:fake", "claude2")
    print(os.environ["HOME"])
else:
    assert cmd == "check"
PY
  cat > "$FCC_CODEX_BIN" <<'FAKE'
#!/usr/bin/env bash
set -eu
[[ $CODEX_HOME == "$HOME" && $* == *"-s read-only"* ]]
cat >/dev/null
echo codex >> "$HOME/paid-starts"
echo '{"type":"item.completed","item":{"type":"command_execution","command":"ls"}}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"ok"}}'
echo '{"type":"turn.completed"}'
FAKE
  chmod +x "$FCC_CODEX_BIN"
  echo "auto | lookup | $tmp/read | read | Find the heading" > "$tmp/planned"
  if bin/fcc-worker swarm --lean -f "$tmp/planned"; then exit 1; fi
  if bin/fcc-worker swarm --plan -F off -f "$tmp/planned"; then exit 1; fi
  bin/codex-free-swarm --plan "$tmp/planned"
  echo "simple | parts | $tmp/read | read | @split [\"Find callers\",\"Find tests\"]" > "$tmp/planned"
  bin/codex-free-swarm --plan "$tmp/planned"
  for i in 1 2; do grep -qx task_class=read "$FCC_WORKER_DIR"/*-parts-"$i"-*/meta; done
  [[ ! -e $HOME/paid-starts ]]
  mkdir -p "$HOME/.config/freeswarm"
  echo enabled > "$HOME/.config/freeswarm/planner"
  echo "auto | hard | $tmp/read | read | Investigate race conditions" > "$tmp/planned"
  if bin/codex-free-swarm --lean "$tmp/planned"; then exit 1; fi
  bin/codex-free-swarm "$tmp/planned"
  rm "$HOME/.config/freeswarm/planner"
  [[ $(wc -l < "$HOME/paid-starts") == 1 ]]
  mkdir "$FCC_WORKER_DIR/busy"
  echo $$ > "$FCC_WORKER_DIR/busy/pid"
  touch "$FCC_WORKER_DIR/busy/active" "$FCC_WORKER_DIR/busy/meta"
  echo "simple | overflow | $tmp/read | read | Find the heading" > "$tmp/planned"
  export FCC_MAX_ACTIVE=1
  timeout 30 bin/codex-free-swarm --plan "$tmp/planned"
  grep -qx planned_route=codex "$FCC_WORKER_DIR"/*-overflow-*/meta
  rc=0
  NO_PLAN=1 timeout 30 bin/codex-free-swarm --plan "$tmp/planned" || rc=$?
  [[ $rc == 1 && $(wc -l < "$HOME/paid-starts") == 2 ]]
  rm "$FCC_WORKER_DIR/busy/active"
  # A failure after a free launch must not cause paid replay.
  echo "simple | refused | $tmp/denied | read | Inspect" > "$tmp/planned"
  if FCC_CLAUDE_BIN=/bin/false bin/codex-free-swarm --plan "$tmp/planned"; then exit 1; fi
  if grep -qx phase=claude "$FCC_WORKER_DIR"/*-refused-*/meta; then exit 1; fi
  [[ $(wc -l < "$HOME/paid-starts") == 2 ]]
  mkdir "$tmp/offline"
  ln -s /bin/false "$tmp/offline/systemctl"
  ln -s /bin/false "$tmp/offline/curl"
  echo "simple | offline | $tmp/read | read | Inspect" > "$tmp/planned"
  PATH="$tmp/offline:$PATH" bin/codex-free-swarm --plan "$tmp/planned"
  grep -qx takeover=off "$FCC_WORKER_DIR"/*-offline-*/meta
  grep -qx planned_route=codex "$FCC_WORKER_DIR"/*-offline-*/meta
  [[ $(wc -l < "$HOME/paid-starts") == 3 ]]
  # Deliberately fail both design jobs before any screenshots or reviewer.
  export FCC_CLAUDE_BIN="$tmp/paid-claude"
  cat > "$FCC_CLAUDE_BIN" <<'FAKE'
#!/usr/bin/env bash
read -r request
[[ $CLAUDE_CONFIG_DIR == "$HOME" && -z ${ANTHROPIC_API_KEY:-} ]] || exit 2
echo claude >> "$HOME/visual-starts"
exit 1
FAKE
  chmod +x "$FCC_CLAUDE_BIN"
  echo "simple | spill | $tmp/read | read | Inspect" > "$tmp/spill"
  if FAKE_OVERFLOW=claude-auto PATH="$tmp/offline:$PATH" bin/codex-free-swarm --plan "$tmp/spill"; then exit 1; fi
  grep -qx planned_route=claude "$FCC_WORKER_DIR"/*-spill-*/meta
  [[ $(wc -l < "$HOME/visual-starts") == 1 ]]
  printf 'visual | inspectui | %s | read | inspect\nauto | designui | %s | write | redesign the landing page\n' "$tmp/read" "$tmp/write" > "$tmp/planned"
  if bin/codex-free-swarm --plan "$tmp/planned"; then exit 1; fi
  grep -qx kind=planned-design "$FCC_WORKER_DIR"/*-designui-*/meta
  grep -qx kind=planned "$FCC_WORKER_DIR"/*-inspectui-*/meta
  [[ $(wc -l < "$HOME/visual-starts") == 3 && $(wc -l < "$HOME/paid-starts") == 3 ]]
  printf 'auto | reviewcx | %s | read | REVIEW_OF: codex inspect changes\nauto | reviewcl | %s | read | REVIEW_OF: claude inspect changes\n' "$tmp/read" "$tmp/read" > "$tmp/planned"
  if bin/codex-free-swarm --plan "$tmp/planned"; then exit 1; fi
  grep -qx account=claude2 "$FCC_WORKER_DIR"/*-reviewcx-*/meta
  grep -qx account=codex:fake "$FCC_WORKER_DIR"/*-reviewcl-*/meta
)
bin/fcc-worker swarm -F off -w -f "$HOME/tasks" > "$tmp/summary"
[[ -e $HOME/regular-read ]]

mkdir "$tmp/mixed-denial"
cat > "$HOME/tasks" <<EOF
free | denied | $tmp/denied | write | create marker
free | mixed-denial | $tmp/mixed-denial | write | create marker
free | fixed | $tmp/fixed | write | create marker
EOF
if bin/fcc-worker swarm --lean -f "$HOME/tasks" > "$tmp/summary"; then exit 1; fi
head -1 "$tmp/summary" | grep -Eq '^[0-9]+-[0-9]+-denied-[0-9]+ .*denied'
grep -q 'mixed-denial-.*denied' "$tmp/summary"
! compgen -G "$FCC_WORKER_DIR/*-mixed-denial-*/handoff.txt" >/dev/null || exit 1
grep -q 'fixed-.* done ' "$tmp/summary"
[[ ! -e $tmp/denied/marker && ! -e $FCC_WORKER_DIR/$(head -1 "$tmp/summary" | cut -d' ' -f1)/handoff.txt ]]

cat > "$HOME/tasks" <<EOF
free | partial | $tmp/partial | write | repair two files
free | pending | $tmp/pending | write | one result went missing
free | malformed | $tmp/malformed | write | edit did not identify file
free | recovered | $tmp/recovered | write | repair two files
EOF
if FCC_FREE_RETRIES=0 bin/fcc-worker swarm --lean -f "$HOME/tasks" > "$tmp/summary"; then exit 1; fi
grep -q 'partial-.*reason=write-failed' "$tmp/summary"
grep -q 'pending-.*reason=write-failed' "$tmp/summary"
grep -q 'malformed-.*reason=write-failed' "$tmp/summary"
grep -q 'recovered-.* done ' "$tmp/summary"

cat > "$HOME/tasks" <<EOF
free | reader | $tmp/read | read | -Fon
free | writer | $tmp/write | write | create marker
EOF
for flags in '--lean -F on' '-F on --lean' '--lean -F on -F off' '--lean -F typo'; do
  if bin/fcc-worker swarm $flags -f "$HOME/tasks" 2>/dev/null; then exit 1; fi
done
if bin/fcc-worker swarm --lean -F '' -f "$HOME/tasks" 2>/dev/null; then exit 1; fi
sed 's/| write |/| --unknown |/' "$HOME/tasks" > "$tmp/invalid"
if bin/fcc-worker swarm --lean -f "$tmp/invalid" 2>/dev/null; then exit 1; fi
! compgen -G "$FCC_WORKER_DIR/*-reader-*" >/dev/null || exit 1
printf '{"ts":%s,"states":{"a/coder":{"state":"ok","seconds":2},"b/two":{"state":"ok","seconds":0.2}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
export FCC_HUD_WAVE=123-456
check=()
expected=-
if bwrap --help 2>/dev/null | grep -F -- --ro-bind-fd >/dev/null; then
  check=(-c 'test -s marker && test -z "${FCC_TEST_SECRET:-}" && ! touch from-check 2>/dev/null')
  expected=pass
else
  if bin/fcc-worker swarm --lean -f "$HOME/tasks" -c true 2>"$tmp/refusal"; then exit 1; fi
  grep -q 'refusing an unsandboxed check' "$tmp/refusal"
  ! compgen -G "$FCC_WORKER_DIR/*-reader-*" >/dev/null || exit 1
  echo 'SKIP: real isolation requires bwrap with --ro-bind-fd; using simulated check results for retry coverage' >&2
fi
output=$(bin/fcc-worker swarm --lean -f "$HOME/tasks" "${check[@]}")
mapfile -t lines <<< "$output"
[[ ${#lines[@]} == 2 && ${lines[0]} == *' done check=- '* && ${lines[1]} == *" done check=$expected "* ]]
test -s "$tmp/write/marker"
for line in "${lines[@]}"; do
  (( ${#line} <= 240 ))
  [[ ! $line =~ [[:cntrl:]] ]]
done
grep -qx -- '-Fon' "$FCC_WORKER_DIR"/*-reader-*/prompt.txt
grep -qx 'allow=Read,Glob,Grep' "$FCC_WORKER_DIR"/*-reader-*/meta
reader=${lines[0]%% *}
grep -qx 'model=b/two' "$FCC_WORKER_DIR/$reader/meta"
grep -qx 'model=a/coder' "$FCC_WORKER_DIR/${lines[1]%% *}/meta"
if FCC_SESSION_ID=other bin/fcc-worker _hud_control retry "$reader"; then exit 1; fi
if FCC_HUD_WAVE=456-123 bin/fcc-worker _hud_control retry "$reader"; then exit 1; fi
conflict="$FCC_WORKER_DIR/conflict"
mkdir "$conflict"
cp "$FCC_WORKER_DIR/$reader/meta" "$conflict/meta"
echo $$ > "$conflict/pid"
retry_denied() {
  if bin/fcc-worker _hud_control retry "$reader"; then exit 1; fi
  ! compgen -G "$FCC_WORKER_DIR/*-reader-r-*" >/dev/null || exit 1
}
retry_denied
echo 2147483647 > "$conflict/pid"
echo "started=$(date +%s)" >> "$conflict/meta"
retry_denied
echo started=1 >> "$conflict/meta"
echo $$ > "$conflict/child"
retry_denied
echo 2147483647 > "$conflict/child"
again=$(bin/fcc-worker _hud_control retry "$reader")
rm -r "$conflict"
for _ in {1..100}; do [[ -s $FCC_WORKER_DIR/$again/exit ]] && break; sleep .1; done
grep -qx 0 "$FCC_WORKER_DIR/$again/exit"
grep -qx takeover=off "$FCC_WORKER_DIR/$again/meta"
# Simulate a failed read after its supervisor has exited. No remaining
# candidate must fail closed; an explicit switch must stay free and pinned.
echo 1 > "$FCC_WORKER_DIR/$reader/exit"
printf '{"ts":%s,"states":{"b/two":{"state":"ok"}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
if bin/fcc-worker _hud_control retry-next "$reader"; then exit 1; fi
printf '{"ts":%s,"states":{"a/coder":{"state":"ok","seconds":2},"b/two":{"state":"ok","seconds":0.2}}}\n' "$(date +%s)" > "$FCC_DIAG_CACHE"
mkdir "$tmp/validate"
# The isolated worker keeps PATH but drops exported test variables.
ln -s "$(command -v python3)" "$tmp/validate/real-python"
cat > "$tmp/validate/python3" <<'PY'
#!/usr/bin/env bash
if [[ ${1:-} == -I && ${2:-} == - && ${3:-} == http://127.0.0.1:8082 && ${4:-} == a/coder ]]; then
  echo yes
else
  exec "${0%/*}/real-python" "$@"
fi
PY
chmod +x "$tmp/validate/python3"
next=$(PATH="$tmp/validate:$PATH" bin/fcc-worker _hud_control retry-next "$reader")
for _ in {1..100}; do [[ -s $FCC_WORKER_DIR/$next/exit ]] && break; sleep .1; done
grep -qx 0 "$FCC_WORKER_DIR/$next/exit"
for field in takeover=off kind=lean pinned=1 model=a/coder; do grep -qx "$field" "$FCC_WORKER_DIR/$next/meta"; done
echo 0 > "$FCC_WORKER_DIR/$reader/exit"
unset FCC_HUD_WAVE
[[ ! -e "$tmp/read/marker" && ! -e "$tmp/write/from-check" && ! -e "$tmp/write/unexpected-import" ]]
id=${lines[1]%% *}
[[ $(bin/fcc-worker result "$id" | wc -c) -gt 4000 ]]
if bin/fcc-worker retry "$id" -m claude 2>/dev/null; then exit 1; fi

echo "free | repair | $tmp/repair | write | create marker" > "$HOME/tasks"
bin/fcc-worker swarm -f "$HOME/tasks" --lean > "$tmp/summary"
grep -q ' done check=- ' "$tmp/summary"
test -s "$tmp/repair/marker"
grep -q 'missing-edit' "$FCC_WORKER_DIR"/*-repair-*/attempts.log
echo "free | unresolved | $tmp/repair | write | create marker" > "$HOME/tasks"
if FCC_FREE_RETRIES=0 bin/fcc-worker swarm --lean -f "$HOME/tasks" > "$tmp/summary"; then exit 1; fi
grep -q 'unresolved-.*reason=missing-edit' "$tmp/summary"

cat > "$HOME/tasks" <<EOF
free | recheck | $tmp/recheck | Read,Glob,Grep,Edit,Write | create marker
free | failed | $tmp/failed | write | expected failure
EOF
if (( ! ${#check[@]} )); then
  # Simulate only the start byte, log and exit status; never run the supplied command.
  cat > "$tmp/bwrap" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == --help ]]; then echo --ro-bind-fd; exit 0; fi
printf +
[[ -s marker && ! -e reject ]] && exit 0
printf '%06000d' 0
echo private-log
exit 1
STUB
  chmod +x "$tmp/bwrap"
fi
touch "$tmp/failed/reject"
if bin/fcc-worker swarm --lean -c 'test -s marker && test ! -e reject || { printf "%06000d" 0; echo private-log; exit 1; }' -f "$HOME/tasks" > "$tmp/summary"; then
  exit 1
fi
grep -q ' done check=pass ' "$tmp/summary"
grep -q ' check-failed check=fail' "$tmp/summary"
! grep -q private-log "$tmp/summary" || exit 1
recheck=("$FCC_WORKER_DIR"/*-recheck-*/)
grep -q private-log "$recheck/check.1.log"
[[ -f $recheck/check.log && ! -s $recheck/check.log ]]
# A sandbox startup failure must not trigger another model or a paid retry.
mkdir "$tmp/startup"
cat > "$tmp/bwrap" <<'STUB'
#!/usr/bin/env bash
[[ $1 == --help ]] || exit 1
echo --ro-bind-fd
STUB
chmod +x "$tmp/bwrap"
echo "free | startup | $tmp/startup | write | create marker" > "$tmp/startup-task"
if bin/fcc-worker swarm --lean -c true -f "$tmp/startup-task" > "$tmp/summary"; then exit 1; fi
grep -q 'startup-.* check-error check=error' "$tmp/summary"
terminal() {
  local d=("$FCC_WORKER_DIR"/????-??????-"$1"-[0-9]*/)
  [[ ${#d[@]} == 1 && $(<"$d/exit") == "$2" ]]
  grep -Fxq "name=$1" "$d/meta"
  [[ $(grep -c 'lane=fcc ' "$d/attempts.log") == "$3" ]]
}
terminal denied 126 1
terminal fixed 0 1
terminal partial 1 1
terminal recovered 0 1
terminal repair 0 2
terminal unresolved 1 1
terminal recheck 0 2
terminal failed 3 2
terminal startup 3 1
mkdir "$tmp/stallchanged" "$tmp/stallclean"
for job in stallchanged stallclean; do
  echo "free | $job | $tmp/$job | write | edit marker" > "$tmp/stall-task"
  if FCC_STALL=3 bin/fcc-worker swarm --lean -f "$tmp/stall-task" > "$tmp/summary"; then exit 1; fi
done
terminal stallchanged 125 1
grep -qx 'retry_blocked=possible edits' "$FCC_WORKER_DIR"/*-stallchanged-*/meta
terminal stallclean 125 2
for job in stallchanged stallclean; do
  echo "simple | plan-$job | $tmp/$job | write | edit marker" > "$tmp/stall-task"
  if FCC_STALL=3 bin/fcc-worker swarm --plan -f "$tmp/stall-task" > "$tmp/summary"; then exit 1; fi
done
terminal plan-stallchanged 125 1
terminal plan-stallclean 125 2
for d in "$FCC_WORKER_DIR"/*-*/; do
  grep -qx 'takeover=off' "$d/meta"
  [[ ! -e $d/active && ! -e $d/queued ]]
  ! grep -q 'lane=claude' "$d/attempts.log" || exit 1
  if [[ -f $d/handoff.txt ]]; then
    [[ $(wc -c < "$d/handoff.txt") -lt 1800 ]]
    ! grep -Eq 'private-log|test -s marker' "$d/handoff.txt" || exit 1
    [[ $(grep '^model=' "$d/meta" | sort -u | wc -l) == 2 ]]
  fi
done
# Only a refused Read, Glob or Grep leaves a good result good; the turn limit and `TOOLS: none` have their own word.
mkdir "$tmp"/{outside,all-refused,no-answer,quoted,no-edit,no-write,no-bash,no-other,maxturns,silent,asked}
printf 'Say what you know.\nTOOLS: none\n' > "$tmp/no-tools.txt"
printf 'Say what you know. An example:\nTOOLS: none\nis a line of a task.\n' > "$tmp/quoted.txt"
{ for job in outside all-refused no-answer no-edit no-write no-bash no-other; do echo "free | $job | $tmp/$job | read | Inspect"; done
  echo "free | silent | $tmp/silent | write | Say what you know; use no tools"
  echo "free | quoted | $tmp/quoted | write | @$tmp/quoted.txt"
  echo "free | asked | $tmp/asked | write | @$tmp/no-tools.txt"
} > "$tmp/own"
if FCC_FREE_RETRIES=0 bin/fcc-worker swarm --lean -f "$tmp/own" > "$tmp/summary"; then exit 1; fi
terminal outside 0 1
grep -qx 'denied_calls=3' "$FCC_WORKER_DIR"/*-outside-*/meta
for job in all-refused no-answer no-edit no-write no-bash no-other; do terminal "$job" 126 1; done
terminal silent 1 1; terminal quoted 1 1
grep -qx 'reason=notools' "$FCC_WORKER_DIR"/*-silent-*/meta
terminal asked 0 1
echo "free | maxturns | $tmp/maxturns | read | Inspect" > "$tmp/own"
if (unset FCC_LEAN_MAX_TURNS; bin/fcc-worker swarm --lean -f "$tmp/own" > "$tmp/summary"); then exit 1; fi
terminal maxturns 1 1
grep -qx 'reason=max-turns' "$FCC_WORKER_DIR"/*-maxturns-*/meta
grep -q 'maxturns-.*reason=max-turns' "$tmp/summary"
! grep -q '^stall_diag=' "$FCC_WORKER_DIR"/*-maxturns-*/meta || exit 1
ln -sfn /bin/false "$tmp/systemctl"
ln -s /bin/false "$tmp/curl"
if bin/fcc-worker swarm --lean -f "$HOME/tasks" > "$tmp/summary" 2>/dev/null; then exit 1; fi
[[ $(grep -c 'failed-to-start' "$tmp/summary") == 2 ]]
[[ $(head -1 "$tmp/summary") == recheck* && $(tail -1 "$tmp/summary") == failed* ]]
echo 'lean swarm: ok'
